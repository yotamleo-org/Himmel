#!/usr/bin/env bash
# New-machine setup for the himmel repo.
# Run once after cloning: bash scripts/setup.sh
set -e

trap 'echo "setup interrupted by signal" >&2; exit 130' INT TERM

SETUP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

WITH_JIRA=0
WITH_GRAPHIFY=0
FILL_ENV=0
setup_extra_args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --with-jira) WITH_JIRA=1 ;;
    --with-graphify) WITH_GRAPHIFY=1 ;;
    --fill-env) FILL_ENV=1 ;;
    --help|-h)
      cat <<'USAGE'
Usage: bash scripts/setup.sh [--with-jira] [--with-graphify] [--fill-env]

Optional flags:
  --with-jira      Require Jira configuration: abort setup if JIRA_PROJECT_KEY
                   is unset. Without the flag the check downgrades to a skip
                   notice and Jira-dependent next-steps are omitted.
  --with-graphify  Install the graphify knowledge-graph CLI (himmel fork) at
                   the end of setup. Without the flag, interactive shells
                   prompt; non-interactive shells skip. Adoption verdict is
                   still open — this only installs the CLI.
  --fill-env       After creating .env, interactively prompt for each must-set
                   value (Enter to skip / keep current). Non-interactive shells
                   no-op. Without the flag, .env keeps the .env.example placeholders.
USAGE
      exit 0
      ;;
    *) setup_extra_args+=("$1") ;;
  esac
  shift
done

mkdir -p "$HOME/.local/bin"
export PATH="$HOME/.local/bin:$PATH"

setup_shell_rc() {
  case "$(basename "${SHELL:-}")" in
    zsh) echo '~'/.zshrc ;;
    bash) echo '~'/.bashrc ;;
    fish) echo '~'/.config/fish/config.fish ;;
    *) echo '~'/.profile ;;
  esac
}

echo "==> himmel setup"
echo ""

_have_tool() ( . "$SETUP_DIR/setup/ensure-tools.sh"; _ensure_have "$1" )
_install_cmd() ( . "$SETUP_DIR/setup/ensure-tools.sh"; _ensure_install_cmd "$1" )

echo "[0/9] Verifying foundational tools on PATH..."
_missing=()
for _tool in bash git node npm bun python3 jq gh mktemp shfmt timeout; do
  if ! _have_tool "$_tool"; then
    _missing+=("$_tool")
  fi
done

if [ "${#_missing[@]}" -gt 0 ]; then
  echo "  Missing: ${_missing[*]} — attempting auto-install of the installable ones..."
  bash "$SETUP_DIR/setup/ensure-tools.sh" "${_missing[@]}" || true
  if [ -x "$HOME/.bun/bin/bun" ] && ! command -v bun >/dev/null 2>&1; then
    PATH="$HOME/.bun/bin:$PATH"; export PATH
    echo "  bun installed to ~/.bun/bin — add it to PATH permanently:"
    echo "    echo 'export PATH=\"\$HOME/.bun/bin:\$PATH\"' >> $(setup_shell_rc)"
  fi
  _still=()
  for _tool in "${_missing[@]}"; do
    _have_tool "$_tool" || _still+=("$_tool")
  done
  _missing=("${_still[@]}")
fi

_bash_major=$(bash -c 'echo "${BASH_VERSION:0:1}"' 2>/dev/null || echo "?")
if [ "$_bash_major" != "?" ] && [ "$_bash_major" -lt 4 ] 2>/dev/null; then
  echo "  WARN bash $BASH_VERSION detected (system default on macOS is 3.2)." >&2
  echo "       Foundational scripts work; a few non-foundational scripts use bash 4+ features (associative arrays)." >&2
  echo "       Fix: brew install bash  (then ensure /opt/homebrew/bin or /usr/local/bin is on PATH)." >&2
fi

if [ "${#_missing[@]}" -gt 0 ]; then
  echo "ERROR: missing required tools: ${_missing[*]}" >&2
  echo "  Install hints (see docs/setup/new-machine.md for full per-platform table):" >&2
  for _tool in "${_missing[@]}"; do
    case "$_tool" in
      bash)    echo "    bash      — brew install bash (macOS) | install bash with your Linux package manager" >&2 ;;
      git)     echo "    git       — brew install git (macOS) | install git with your Linux package manager" >&2 ;;
      node)    echo "    node      — https://nodejs.org (need v18+; nvm or fnm also works)" >&2 ;;
      npm)     echo "    npm       — bundled with node 18+; if missing, reinstall node" >&2 ;;
      bun)     echo "    bun       — https://bun.sh (runs handover armed-resume, qmd search, the Telegram bridge, obsidian-triage tools)" >&2 ;;
      python3) echo "    python3   — 3.10+; system python on most distros, brew install python on macOS" >&2 ;;
      jq)      echo "    jq        — brew install jq (macOS) | install jq with your Linux package manager" >&2 ;;
      gh)      echo "    gh        — https://cli.github.com (GitHub CLI v2.x)" >&2 ;;
      mktemp)  echo "    mktemp    — usually bundled with coreutils; reinstall coreutils" >&2 ;;
      shfmt)   echo "    shfmt     — $(_install_cmd shfmt)" >&2 ;;
      timeout) echo "    timeout   — $(_install_cmd timeout) (timeout or gtimeout is enough)" >&2 ;;
    esac
  done
  exit 1
fi
echo "  All foundational tools present."
echo ""

REPO_ROOT="$(git rev-parse --show-toplevel)"
cd "$REPO_ROOT"
# shellcheck source=lib/qmd-bin.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/qmd-bin.sh"
# shellcheck source=lib/graphify-bin.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/graphify-bin.sh"

if ! command -v claude >/dev/null 2>&1; then
  echo "  NOTE: 'claude' (Claude Code CLI) not found — himmel is a Claude Code harness;" >&2
  echo "        you need it to use himmel. Install: curl -fsSL https://claude.ai/install.sh | bash" >&2
  echo ""
fi

if gh auth setup-git >/dev/null 2>&1; then
  echo "  git wired to gh credential helper (gh auth setup-git)."
else
  echo "  NOTE: 'gh auth setup-git' skipped (gh not ready) — run it after 'gh auth login'." >&2
fi
echo ""

echo "[0.4/9] Verifying JIRA_PROJECT_KEY..."
_jira_mode=optional
if [ "$WITH_JIRA" = "1" ]; then _jira_mode=required; fi
if ! bash "$REPO_ROOT/scripts/setup/check-jira-key.sh" "$_jira_mode"; then
  echo "setup: JIRA_PROJECT_KEY check failed (mode=$_jira_mode)" >&2
  exit 1
fi
echo ""

echo "[0.45/9] Choosing the tracker and forge..."
bash "$REPO_ROOT/scripts/setup/choose-mode.sh" "$REPO_ROOT" || echo "  WARNING: choose-mode failed; continuing." >&2
echo ""

echo "[0.5/9] Resolving USER_SLUG..."
_user_slug_manual=0
_slug_rc=0
_resolved_slug=$(bash "$REPO_ROOT/scripts/setup/check-user-slug.sh" --dotenv-root "$REPO_ROOT") || _slug_rc=$?
if [ "$_slug_rc" -eq 0 ]; then
  export USER_SLUG="$_resolved_slug"
else
  _user_slug_manual=1
  if [ "$_slug_rc" -ne 3 ]; then
    echo "  WARNING: check-user-slug.sh exited rc=$_slug_rc (expected 0 or 3); treating USER_SLUG as unresolved." >&2
  fi
fi
echo ""

echo "[1/9] Installing pre-commit..."
if command -v pre-commit &>/dev/null; then
  echo "  pre-commit already on PATH — skipping install"
elif command -v uv &>/dev/null; then
  uv tool install pre-commit --quiet
elif command -v pipx &>/dev/null; then
  pipx install pre-commit
else
  echo "ERROR: need uv or pipx to install pre-commit (PEP 668 blocks raw pip)." >&2
  echo "  Install uv: curl -LsSf https://astral.sh/uv/install.sh | sh" >&2
  exit 1
fi

echo "[2/9] Installing git hooks (pre-commit, pre-push, commit-msg, reference-transaction, post-checkout)..."
pre-commit install
if ! bash "$REPO_ROOT/scripts/hooks/install-commit-slots.sh"; then
  echo "  WARNING: commit slots not installed (see above). Setup continues." >&2
fi
pre-commit install --hook-type pre-push
if ! bash "$REPO_ROOT/scripts/hooks/install-cr-pre-push-legacy.sh"; then
  echo "  WARNING: CR pre-push legacy hook not installed (see above). Setup continues; the push-time self-heal retries this install on first push." >&2
fi
pre-commit install --hook-type commit-msg
if ! bash "$REPO_ROOT/scripts/hooks/install-main-ref-transaction.sh"; then
  echo "  WARNING: main-branch reference-transaction guard not installed (see above). Setup continues." >&2
fi
bash "$REPO_ROOT/scripts/hooks/install-worktree-owner-hook.sh" || echo "  WARNING: worktree owner hook not installed. Setup continues without owner records." >&2

echo "[3/9] Installing Jira + Bitbucket CLIs..."
if command -v node &>/dev/null; then
  if [ -d "$REPO_ROOT/scripts/jira/node_modules" ] && [ -f "$REPO_ROOT/scripts/jira/dist/index.js" ]; then
    echo "  jira CLI already built (node_modules + dist present) -- skipping install + build"
    echo "  (force rebuild: rm -rf scripts/jira/node_modules scripts/jira/dist && bash scripts/setup.sh)"
  else
    (cd "$REPO_ROOT/scripts/jira" \
      && npm install --silent \
      && npm run build --silent \
      && NPM_CONFIG_PREFIX="$HOME/.local" npm link)
    echo "  jira CLI installed. Run: jira --help"
  fi
else
  echo "  node not found -- skipping Jira CLI. Install Node 18+ then run:"
  echo "  cd scripts/jira && npm install && npm run build && NPM_CONFIG_PREFIX=\"\$HOME/.local\" npm link"
fi

if command -v node &>/dev/null && [ -f "$REPO_ROOT/scripts/bitbucket/package.json" ]; then
  if [ -d "$REPO_ROOT/scripts/bitbucket/node_modules" ] && [ -f "$REPO_ROOT/scripts/bitbucket/dist/index.js" ]; then
    echo "  Bitbucket CLI already built (node_modules + dist present) -- skipping."
  elif (cd "$REPO_ROOT/scripts/bitbucket" && npm install --silent && npm run build --silent); then
    echo "  Bitbucket CLI built (used only when the repo origin is a Bitbucket Cloud remote)."
  else
    echo "  WARNING: Bitbucket CLI build failed -- continuing (only needed for a Bitbucket forge)." >&2
  fi
fi

echo "[4/9] Registering qmd collection 'himmel'..."
bash "$REPO_ROOT/scripts/lib/fix-qmd-stub.sh" || echo "  WARNING: fix-qmd-stub failed — continuing." >&2
if has_qmd; then
  qmd_register_collection "$REPO_ROOT" himmel || true
else
  echo "  qmd not available — skipping. Install: $(qmd_install_hint)"
fi

echo "[5/9] Checking .env..."
if [ ! -f ".env" ]; then
  if [ -f ".env.example" ]; then
    cp .env.example .env
    echo "  Created .env from .env.example -- fill in JIRA_API_TOKEN before running: jira list"
  else
    echo "  No .env.example found -- skipping"
  fi
else
  echo "  .env already exists -- skipping"
fi
if [ "$FILL_ENV" = "1" ] && [ -f ".env" ]; then
  bash "$REPO_ROOT/scripts/setup/fill-env.sh" "$REPO_ROOT/.env" "$REPO_ROOT/.env.example" \
    || echo "  WARNING: fill-env failed; continuing." >&2
elif [ -f ".env" ]; then
  echo "  (re-run with --fill-env to be prompted for .env values)"
fi

echo "[6/9] Handover root check..."
if handover_output=$(bash "$REPO_ROOT/scripts/handover-link.sh" doctor 2>&1); then
  while IFS= read -r _line; do echo "  $_line"; done <<< "$handover_output"
else
  echo "  WARNING: handover-link doctor reported misconfiguration:" >&2
  while IFS= read -r _line; do echo "    $_line" >&2; done <<< "$handover_output"
  echo "  Fix by either unsetting HANDOVER_DIR (falls back to <repo>/handovers)" >&2
  echo "  or pointing it at an existing directory before launching Claude Code." >&2
  echo "  Setup continues — re-run handover-link doctor at any time to verify." >&2
fi

echo ""

echo "[7/9] Telegram bridge onboarding..."
if ! bash "$REPO_ROOT/scripts/setup/onboard-telegram.sh"; then
  echo "  WARNING: onboard-telegram reported a problem; setup continues." >&2
fi
echo ""

_user_scope=0
_detect_rc=0
CLAUDE_CONFIG_DIR="$HOME/.claude" bash "$REPO_ROOT/scripts/lib/user-scope-install.sh" || _detect_rc=$?
if [ "$_detect_rc" -ne 1 ]; then _user_scope=1; fi

echo "[8/9] Installing Claude plugins (user scope)..."
if [ "$_user_scope" -eq 0 ]; then
  echo "  Skipped: a new install is per project (see step 9)."
elif command -v claude >/dev/null 2>&1; then
  if ! bash "$REPO_ROOT/scripts/machine-setup/install-plugins.sh" --scope user; then
    echo "  WARNING: install-plugins reported a problem; setup continues." >&2
  fi
else
  echo "  Skipped: 'claude' not on PATH (install it, then re-run setup)."
fi
echo ""

_user_settings="$HOME/.claude/settings.json"
if [ "$_user_scope" -eq 1 ]; then
  echo "[9/9] Wiring statusline + HIMMEL_REPO + UNIVERSAL hooks (user scope)..."
  if ! bash "$REPO_ROOT/scripts/lib/wire-statusline.sh" "$_user_settings" "$REPO_ROOT"; then
    echo "  WARNING: wire-statusline failed; setup continues." >&2
  fi
  if ! bash "$REPO_ROOT/scripts/lib/wire-himmel-repo.sh" "$_user_settings" "$REPO_ROOT"; then
    echo "  WARNING: wire-himmel-repo failed; setup continues." >&2
  fi
  bash "$REPO_ROOT/scripts/lib/wire-pretooluse-hooks.sh" "$_user_settings" "$REPO_ROOT" \
    || echo "  WARNING: wire-pretooluse-hooks failed; setup continues." >&2
  bash "$REPO_ROOT/scripts/lib/wire-pretooluse-hooks.sh" --sessionstart "$_user_settings" "$REPO_ROOT" "inject-initiative.sh" \
    || echo "  WARNING: wire SessionStart inject-initiative failed; setup continues." >&2
  if ! bash "$REPO_ROOT/scripts/lib/detect-hook-dup.sh" "$_user_settings" "$REPO_ROOT/.claude/settings.json" "$REPO_ROOT"; then
    :
  fi
else
  echo "[9/9] Skipped: in your user settings only the session history period is set, when it is missing. To install himmel, go to your own project:"
  echo "  cd <your-project>"
  echo "  node \"$REPO_ROOT/scripts/himmelctl/bin.js\" install --scope project"
fi
if ! ( . "$REPO_ROOT/scripts/lib/settings-write.sh" && settings_keep_history "$_user_settings" ); then
  echo "  WARNING: the session history period was not set; setup continues." >&2
fi
echo ""

echo "OPTIONAL: graphify (knowledge-graph CLI)..."
_install_graphify=0
if [ "$WITH_GRAPHIFY" = "1" ]; then
  _install_graphify=1
elif [ -t 0 ] && [ -t 1 ]; then
  printf "  Install graphify (knowledge-graph CLI) now? [y/N] "
  read -r _ans
  case "$_ans" in
    [yY]|[yY][eE][sS]) _install_graphify=1 ;;
  esac
else
  echo "  Skipped (non-interactive, no --with-graphify flag)."
fi

if [ "$_install_graphify" = "1" ]; then
  if graphify_install; then
    graphify_register_mcp_on_demand
    graphify_price_hooks
  else
    echo "  WARNING: graphify install failed; setup continues." >&2
  fi
else
  if [ "$WITH_GRAPHIFY" != "1" ] && { [ -t 0 ] && [ -t 1 ]; }; then
    echo "  Skipped. Install later: $(graphify_install_hint)"
  fi
fi
echo ""

echo "Setup complete."
echo ""
if [ "$_user_slug_manual" = "1" ]; then
  if _refreshed_slug=$(bash "$REPO_ROOT/scripts/setup/check-user-slug.sh" --dotenv-root "$REPO_ROOT" 2>/dev/null); then
    export USER_SLUG="$_refreshed_slug"
    _user_slug_manual=0
  else
    _footer_slug_rc=$?
    if [ "$_slug_rc" -ne 3 ]; then
      _slug_rc="$_footer_slug_rc"
    fi
  fi
fi
if [ "$_user_slug_manual" = "1" ]; then
  if [ "$_slug_rc" -eq 3 ]; then
    echo "STILL MANUAL: USER_SLUG did not resolve (see [0.5/9] above)."
    echo "  Handover bucket paths, registry.json and scratch dir names cannot be"
    echo "  derived until you set ONE of: USER_SLUG in your shell/.env, an"
    echo "  authenticated forge CLI (gh auth login), or git config --global user.name."
    echo "  No re-run of setup is needed — each consumer resolves the slug when it runs."
    echo ""
  else
    echo "STILL MANUAL: USER_SLUG could NOT be verified (check-user-slug.sh exited rc=$_slug_rc);"
    echo "  treat it as unresolved until you have checked, not as confirmed unresolved."
    echo "  Handover bucket paths, registry.json and scratch dir names may or may not be"
    echo "  derivable — run 'bash scripts/setup/check-user-slug.sh --dotenv-root .' from"
    echo "  your checkout root to see why the probe itself failed, then set USER_SLUG in"
    echo "  your shell/.env once you know."
    echo "  No re-run of setup is needed — each consumer resolves the slug when it runs."
    echo ""
  fi
fi
echo "NEXT: read docs/getting-started.md (clone-to-first-loop in ~15 min),"
echo "      then start your first loop with /worktree."
echo ""
echo "Quick checks:"
echo "  - Ensure ~/.local/bin is on PATH (uv, jira, pre-commit land there)."
echo "    If 'jira'/'pre-commit' is not found in a fresh shell, add to $(setup_shell_rc):"
echo "        export PATH=\"\$HOME/.local/bin:\$PATH\""
echo "  - pre-commit run --all-files   # all hooks green"
echo "  - qmd status                   # qmd index registered"
if [ "$WITH_JIRA" = "1" ] || [ -n "${JIRA_PROJECT_KEY:-}" ]; then
  echo "  - Edit .env (set JIRA_API_TOKEN), then: jira list"
else
  echo "  - Jira is optional: set JIRA_* in .env when ready, then: jira list"
fi
echo ""
echo "Everything beyond the core is opt-in (Jira, luna vault, Telegram, hermes) —"
echo "the harness runs without any of them. You stay in control: every guard has an"
echo "off-switch (see docs/getting-started.md and docs/internals/enforcement.md)."
echo ""
echo "Handover state: Mode A (default) lives in <repo>/handovers/, tracked in git."
echo "  Mode B: export HANDOVER_DIR=/path/to/external/handovers in the launching"
echo "  shell to keep it in a separate repo. The resolver fails closed on a bad path."
