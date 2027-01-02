#!/usr/bin/env bash
# Promise: uninstall keeps protected settings, trust keys, session hooks and git hooks the user edited, as in test-uninstall-provenance.sh.
# feature: install
# selector: names test-uninstall-provenance.sh testlib-uninstall-provenance.sh install-plugins.sh settings.json adopt.sh index.js hud-custom-lines.sh unwire-user-claude-md.sh install.sh wire-pretooluse-hooks.sh wire-himmel-repo.sh wire-statusline.sh wire-luna-vault.sh block-read-secrets.sh inject-initiative.sh .claude/settings.json docs/setup/user-scope-claude-md-template.md marketplace/plugins/claude-hud/dist/index.js scripts/adopt.sh scripts/hooks/block-read-secrets.sh scripts/lib/provenance-identity.sh scripts/lib/provenance.sh scripts/lib/wire-pretooluse-hooks.sh scripts/statusline/hud-custom-lines.sh scripts/uninstall.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-uninstall-provenance.sh" --part b
