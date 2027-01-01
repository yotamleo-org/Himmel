#!/usr/bin/env bash
# macos.sh — ALPHA macOS installer for the himmel auto-arm chain, plus the brew dev toolchain (git node jq python bash coreutils shfmt shellcheck gitleaks gh) and uv + bun.
# --toolchain-only: install just the brew toolchain, uv and bun, then exit (non-zero if any of them failed).
set -euo pipefail

HIMMEL_PATH="${HIMMEL_PATH:-$(cd "$(dirname "$0")/../.." && pwd)}"
CLAUDE_DIR="${CLAUDE_DIR:-$HOME/.claude}"
SETTINGS="$CLAUDE_DIR/settings.json"

TOOLCHAIN_ONLY=0
[ "${1:-}" = "--toolchain-only" ] && TOOLCHAIN_ONLY=1
TOTAL_STEPS=11
[ "$TOOLCHAIN_ONLY" -eq 1 ] && TOTAL_STEPS=4
STEP=0
FAILURES=()
step() {
  STEP=$((STEP + 1))
  echo ""
  echo "══════════════════════════════════════════════"
  echo "[$STEP/$TOTAL_STEPS] $1"
  echo "══════════════════════════════════════════════"
}
fail_nonfatal() {
  echo "  WARNING: $1 failed — continuing"
  FAILURES+=("Step $STEP: $1")
}

# shellcheck source=installer-pins.sh
. "$HIMMEL_PATH/scripts/machine-setup/installer-pins.sh"
shq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
version_ge() {
  local IFS=. i a b
  local -a have want
  read -r -a have <<< "$1"
  read -r -a want <<< "$2"
  for i in 0 1 2; do
    a="${have[i]:-0}"; a="${a%%[!0-9]*}"
    b="${want[i]:-0}"; b="${b%%[!0-9]*}"
    [ "${a:-0}" -gt "${b:-0}" ] && return 0
    [ "${a:-0}" -lt "${b:-0}" ] && return 1
  done
  return 0
}
require_min_version() {
  if ! version_ge "$2" "$3"; then
    echo "  $1 $2 is older than the pinned $3 — run: brew upgrade $1" >&2
    return 1
  fi
}

echo "════════════════════════════════════════"
echo "himmel macOS installer — *** ALPHA (unvalidated) ***"
echo "  Assumes the Claude CLI and a himmel clone are already installed."
echo "  Please validate auto-arm fires, uv/bun resolve, and file an issue if not."
echo "════════════════════════════════════════"

HAVE_BREW=0
step "Verify Homebrew is present (installs uv + bun below)"
{
  if command -v brew >/dev/null 2>&1; then
    HAVE_BREW=1
    echo "  brew found: $(brew --version 2>/dev/null | head -1)"
  else
    echo "  Homebrew not found — install it from https://brew.sh, then re-run this script"
    echo "  to get uv/bun. Proceeding WITHOUT them (both steps below will skip)."
    false
  fi
} || fail_nonfatal "Homebrew not found — uv/bun install skipped"

step "Install the dev toolchain via Homebrew (git node jq python bash coreutils shfmt shellcheck gitleaks gh ffmpeg ripgrep fd)"
{
  if [ "$HAVE_BREW" -eq 1 ]; then
    brew install git node jq python bash coreutils shfmt shellcheck gitleaks gh && brew install ffmpeg ripgrep fd
  else
    echo "  skipped: Homebrew not found (see previous step) — install the tools with Homebrew and re-run." >&2
    false
  fi
} || fail_nonfatal "install dev toolchain"

step "Install uv + uvx via Homebrew (installs pre-commit)"
{
  if [ "$HAVE_BREW" -eq 1 ]; then
    brew install uv
    uv --version
    require_min_version uv "$(uv --version | awk '{print $2}')" "$UV_VERSION"
  else
    echo "  skipped: Homebrew not found (see previous step) — install uv manually (https://astral.sh/uv) or install Homebrew and re-run." >&2
    false
  fi
} || fail_nonfatal "install uv"

step "Install bun via Homebrew (qmd fork updater + jira CLI hard dependency)"
{
  if [ "$HAVE_BREW" -eq 1 ]; then
    brew tap oven-sh/bun
    brew install oven-sh/bun/bun
    bun --version
    require_min_version bun "$(bun --version)" "$(tr -d '[:space:]' < "$HIMMEL_PATH/.bun-version")"
  else
    echo "  skipped: Homebrew not found (see previous step) — install bun manually (https://bun.sh) or install Homebrew and re-run." >&2
    false
  fi
} || fail_nonfatal "install bun"

if [ "$TOOLCHAIN_ONLY" -eq 1 ]; then
  [ ${#FAILURES[@]} -eq 0 ] || { printf '%s\n' "${FAILURES[@]}" >&2; exit 1; }
  echo "toolchain installed."
  exit 0
fi

USER_SCOPE=0
DETECT_RC=0
CLAUDE_CONFIG_DIR="$CLAUDE_DIR" bash "$HIMMEL_PATH/scripts/lib/user-scope-install.sh" || DETECT_RC=$?
if [ "$DETECT_RC" -ne 1 ]; then USER_SCOPE=1; fi

step "Wire the himmel statusline (the cap trigger)"
{
  if [ "$USER_SCOPE" -eq 1 ]; then
    bash "$HIMMEL_PATH/scripts/lib/wire-statusline.sh" "$SETTINGS" "$HIMMEL_PATH"
  else
    echo "  skipped: a new install is per project; your user settings are left alone."
  fi
} || fail_nonfatal "wire statusline"

step "Register auto-arm-on-cap PreToolUse hook"
{
  ARM_HOOK="$HIMMEL_PATH/scripts/hooks/auto-arm-on-cap.sh"
  if [ "$USER_SCOPE" -eq 0 ]; then
    echo "  skipped: a new install is per project; your user settings are left alone."
  elif [ ! -f "$SETTINGS" ]; then
    echo "  ERROR: settings.json missing at $SETTINGS — the statusline step did not create it"
    fail_nonfatal "register auto-arm hook"
  elif [ ! -f "$ARM_HOOK" ]; then
    echo "  ERROR: hook script not found: $ARM_HOOK"
    fail_nonfatal "register auto-arm hook"
  else
    REG_ARGS=("$SETTINGS" "bash \"$ARM_HOOK\"")
    [ "${MACOS_ASSUME_YES:-0}" = "1" ] && REG_ARGS+=("--assume-yes")
    if [ "${MACOS_ASSUME_YES:-0}" != "1" ] && [ ! -t 0 ]; then
      echo "  skipped: no terminal on stdin to confirm, so the hook is not registered unasked."
      echo "  Register it later: MACOS_ASSUME_YES=1 bash \"$HIMMEL_PATH/scripts/machine-setup/macos.sh\" (or run it from a terminal)."
    else
      bash "$HIMMEL_PATH/scripts/lib/register-auto-arm-hook.sh" "${REG_ARGS[@]}"
    fi
  fi
} || fail_nonfatal "register auto-arm hook"

step "Verify the crontab scheduler backend (macOS uses crontab, not atrun)"
{
  if command -v crontab >/dev/null 2>&1; then
    echo "  crontab present."
    echo "  NOTE (ALPHA): on modern macOS, cron may need Full Disk Access granted"
    echo "  to /usr/sbin/cron (System Settings → Privacy & Security → Full Disk"
    echo "  Access). If auto-arm never fires, check this first and file an issue."
  else
    echo "  WARNING: crontab not found — auto-arm cannot schedule a resume."
    echo "  (ALPHA: please file an issue.)"
  fi
} || fail_nonfatal "verify crontab backend"

step "Report scheduler-backend status"
{
  # shellcheck source=scripts/lib/scheduler-backend.sh
  # shellcheck disable=SC1091
  if . "$HIMMEL_PATH/scripts/lib/scheduler-backend.sh" 2>/dev/null; then
    echo "  scheduler backend status: $(scheduler_backend_status) ($(scheduler_backend_os))"
  fi
} || fail_nonfatal "report scheduler-backend status"

step "Seed operator leak denylist (private tooling — skipped if absent)"
{
  SEEDER="$HIMMEL_PATH/scripts/lib/seed-leak-denylist.sh"
  if [ -f "$SEEDER" ]; then bash "$SEEDER"; else echo "  skipped: $SEEDER not present (public/adopter clone)"; fi
} || fail_nonfatal "seed leak denylist"

step "Report the Codex sandbox floor (read-only; the root install is yours to run)"
{
  bash "$HIMMEL_PATH/scripts/machine-setup/codex-floor-advisory.sh"
} || fail_nonfatal "report Codex sandbox floor"

step "Hand off to the himmelctl install wizard (cadences, plugins, hooks)"
{
  WIZARD_SCOPE=()
  [ "$USER_SCOPE" -eq 0 ] || WIZARD_SCOPE=(--default-scope user)
  if [ "$USER_SCOPE" -eq 0 ]; then
    echo "  A new install is per project. Go to your own project and run:"
    echo "  cd <your-project>"
    printf '  HIMMELCTL_REPO_ROOT=%s bash %s\n' "$(shq "$HIMMEL_PATH")" "$(shq "$HIMMEL_PATH/scripts/himmelctl/bootstrap.sh")"
  elif [ ! -t 0 ] && [ "${HIMMELCTL_INTERACTIVE:-}" != "1" ]; then
    echo "  skipped: no terminal on stdin, and the wizard needs one (or --from-profile)."
    printf '  Run it later from a terminal: HIMMELCTL_REPO_ROOT=%s bash %s %s\n' "$(shq "$HIMMEL_PATH")" "$(shq "$HIMMEL_PATH/scripts/himmelctl/bootstrap.sh")" "${WIZARD_SCOPE[*]-}"
  else
    HIMMELCTL_REPO_ROOT="$HIMMEL_PATH" bash "$HIMMEL_PATH/scripts/himmelctl/bootstrap.sh" ${WIZARD_SCOPE[@]+"${WIZARD_SCOPE[@]}"}
  fi
} || fail_nonfatal "himmelctl install wizard hand-off"

echo ""
echo "════════════════════════════════════════"
echo "macOS ALPHA setup complete."
if [ ${#FAILURES[@]} -gt 0 ]; then
  echo "Non-fatal failures:"
  for f in "${FAILURES[@]}"; do echo "  - $f"; done
fi
echo "This installer is ALPHA — please validate auto-arm fires and file issues at"
echo "the himmel repo if anything is wrong."
echo "════════════════════════════════════════"
