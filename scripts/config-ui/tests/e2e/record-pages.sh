#!/usr/bin/env bash
# The command for `before-after run` on a change of the web pages: pictures of the named pages, wide and on a phone,
# filled with made-up data. docs/internals/pr-evidence.md says how to start it.
# usage: record-pages.sh <page>...    such as: record-pages.sh config 'status?view=workflow'
set -euo pipefail
[ $# -gt 0 ] || { sed -n 4p "$0" >&2; exit 2; }
: "${BEFORE_AFTER_OUT:?start it with before-after run}"
cd "$(dirname "${BASH_SOURCE[0]}")"
if ! command -v bun >/dev/null; then
  npm install --silent --prefix "$HOME/bun" "bun@$(cat ../../../../.bun-version)"
  export PATH="$HOME/bun/node_modules/.bin:$PATH"
fi
bun install --frozen-lockfile
if [ -x /usr/bin/chromium ]; then export CHROMIUM=/usr/bin/chromium; else ./node_modules/.bin/playwright install chromium; fi
RECORD_PAGES="$(printf '%s\n' "$@")" ./node_modules/.bin/playwright test -c playwright.record.config.ts record-pages
