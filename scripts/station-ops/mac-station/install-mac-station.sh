#!/usr/bin/env bash
# install-mac-station.sh — scripted himmel install for a Mac station (see --help).
# standalone-cli: operator — run once on a new Mac station after cloning himmel
set -uo pipefail

usage() {
  cat <<'EOF'
install-mac-station.sh [--profile FILE] [--log-dir DIR] [--update]

Scripted himmel install for a Mac that is a station: no prompt, answers from a saved profile, the
codex lane, then status and doctor. Run it from inside a himmel clone (the clone this script is in).

  --profile FILE  himmelctl answers file (default: mac-station.install-profile.json beside this script)
  --log-dir DIR   run log directory (default: $HIMMEL_STATION_LOG_DIR, else ~/himmel_tmp/mac-station-install)
  --update        fast-forward the clone from origin/main first

Env: HIMMEL_GIT_NAME and HIMMEL_GIT_EMAIL set a global git identity when none exists; without them
it comes from the signed-in gh account (its noreply address). TRACKER and FORGE (default local,
github) preset the two prompts of scripts/setup.sh. No token is read or written: gh, claude and
codex sign-in stay manual.
EOF
}

[ "$(uname -s)" = Darwin ] || { echo "install-mac-station: macOS only" >&2; exit 2; }

H="$(cd "$(dirname "$0")/../../.." && pwd)"
PROFILE="$(cd "$(dirname "$0")" && pwd)/mac-station.install-profile.json"
LOG_DIR="${HIMMEL_STATION_LOG_DIR:-$HOME/himmel_tmp/mac-station-install}"
UPDATE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --profile) [ $# -ge 2 ] || { echo "--profile needs a file" >&2; exit 2; }; PROFILE="$2"; shift 2 ;;
    --log-dir) [ $# -ge 2 ] || { echo "--log-dir needs a directory" >&2; exit 2; }; LOG_DIR="$2"; shift 2 ;;
    --update) UPDATE=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -f "$PROFILE" ] || { echo "install-mac-station: profile not found: $PROFILE" >&2; exit 2; }

LOG="$LOG_DIR/install-$(date +%Y%m%d-%H%M%S).log"
mkdir -p "$LOG_DIR" || exit 1
cd "$H" || exit 1
exec > >(tee "$LOG") 2>&1

echo "== 1. tools (the generic macOS installer, toolchain only)"
bash "$H/scripts/machine-setup/macos.sh" --toolchain-only || exit 1
eval "$(/opt/homebrew/bin/brew shellenv 2>/dev/null || /usr/local/bin/brew shellenv)"

echo "== 2. git identity"
if ! git config --global user.email >/dev/null; then
  if [ -n "${HIMMEL_GIT_NAME:-}" ] && [ -n "${HIMMEL_GIT_EMAIL:-}" ]; then
    git config --global user.name "$HIMMEL_GIT_NAME"
    git config --global user.email "$HIMMEL_GIT_EMAIL"
  elif login="$(gh api user -q .login 2>/dev/null)" && uid="$(gh api user -q .id 2>/dev/null)" && [ -n "$login" ] && [ -n "$uid" ]; then
    git config --global user.name "$login"
    git config --global user.email "$uid+$login@users.noreply.github.com"
  else
    echo "no git identity: set HIMMEL_GIT_NAME and HIMMEL_GIT_EMAIL, or sign in with gh" >&2
    exit 1
  fi
fi

echo "== 3. himmel clone"
if [ "$UPDATE" -eq 1 ]; then
  git fetch -q origin main || exit 1
  git merge --ff-only origin/main || exit 1
fi
git log -1 --format='himmel at %H %s'

echo "== 4. contributor gates (setup.sh, its two prompts preset)"
HIMMEL_USER_SCOPE_INSTALL=1 TRACKER="${TRACKER:-local}" FORGE="${FORGE:-github}" bash scripts/setup.sh </dev/null || exit 1

echo "== 5. install from the saved answers ($PROFILE)"
HIMMEL_USER_SCOPE_INSTALL=1 node scripts/himmelctl/bin.js install --from-profile "$PROFILE" || exit 1

echo "== 6. codex companion"
if command -v codex >/dev/null 2>&1; then
  bash scripts/codex/install-himmel-codex.sh || exit 1
else
  echo "codex is not installed: skipped (install it and re-run this script)"
fi

echo "== 7. checks"
node scripts/himmelctl/bin.js status | grep -v '^n/a'
doctor_out="$(bash scripts/himmel-doctor.sh 2>&1)"
printf '%s\n' "$doctor_out" | grep -E '^(WARN|FAIL)|Summary'
echo "log: $LOG"
case "$doctor_out" in
  *"Summary: 0 FAIL"*) ;;
  *) echo "doctor reported a FAIL or did not finish" >&2; exit 1 ;;
esac
