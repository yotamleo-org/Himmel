#!/usr/bin/env bash
# onboard-telegram.sh — scaffold the Telegram bridge's channel dir and token file on a fresh machine.
# Exit: 0 ok, 1 the directory or file could not be written.
set -uo pipefail

case "${1:-}" in
  -h|--help)
    cat <<'USAGE'
onboard-telegram.sh - create the Telegram bridge's channel directory and an empty token file.

Usage: onboard-telegram.sh
An existing .env stays as it is. It never writes access.json and never starts the
bridge: pairing and the start are yours, and it prints how. A token allows one
running bridge only (docs/internals/telegram-bridge.md).
Environment: TELEGRAM_CHANNEL_DIR (default ~/.claude/channels/telegram).
Exit codes: 0 done (also with no token or pairing yet), 1 the directory or file could not be written.
USAGE
    exit 0 ;;
esac

CHANNEL_DIR="${TELEGRAM_CHANNEL_DIR:-$HOME/.claude/channels/telegram}"

echo "-- Telegram bridge onboarding (scaffold-only) --"

if ! mkdir -p "$CHANNEL_DIR"; then
  echo "ERR onboard-telegram: cannot create $CHANNEL_DIR" >&2
  exit 1
fi
echo "  channel dir: $CHANNEL_DIR"

if [ -z "${TELEGRAM_CHANNEL_DIR:-}" ] && bash "$(dirname "${BASH_SOURCE[0]}")/../lib/himmel-secrets" get --bridge --no-dotenv TELEGRAM_BOT_TOKEN >/dev/null 2>&1; then
  echo "  bot token: in the keyring"
elif [ -f "$CHANNEL_DIR/.env" ]; then
  if grep -qE '^TELEGRAM_BOT_TOKEN=..*' "$CHANNEL_DIR/.env" 2>/dev/null; then
    echo "  .env: present (token set)"
  else
    echo "  .env: present but TELEGRAM_BOT_TOKEN is empty — fill it (token from @BotFather)"
  fi
else
  if ! cat > "$CHANNEL_DIR/.env" <<'ENV_TMPL'
# Telegram bot token for the himmel bun bridge
# (see docs/internals/telegram-bridge.md). Get one from @BotFather, then fill:
TELEGRAM_BOT_TOKEN=
ENV_TMPL
  then
    echo "ERR onboard-telegram: cannot write $CHANNEL_DIR/.env" >&2
    exit 1
  fi
  echo "  .env: created template — fill TELEGRAM_BOT_TOKEN before starting the bridge"
fi

if [ -f "$CHANNEL_DIR/access.json" ]; then
  echo "  access.json: present (pairing configured)"
else
  echo "  access.json: MISSING — pairing is an operator step (never written by setup):"
  echo "    create $CHANNEL_DIR/access.json with:"
  echo '      {"allowFrom":["<your-telegram-user-id>"]}'
  echo "    The allowlist is an injection surface; restart the bridge yourself after edits."
fi

if command -v bun >/dev/null 2>&1; then
  echo "  bun: $(bun --version 2>/dev/null || echo present)"
else
  echo "  bun: MISSING — bridge runtime. Install: https://bun.sh"
fi

echo "  bridge bring-up (run yourself once token + pairing are in place):"
echo "    (cd scripts/telegram && bun supervisor.ts)"
echo "    reboot persistence (optional): scripts/telegram/README.md"
echo "  or set up the token, pairing and the bridge with one command (run it in your own Terminal):"
echo "    bash scripts/remote-setup/remote-setup.sh bot"

exit 0
