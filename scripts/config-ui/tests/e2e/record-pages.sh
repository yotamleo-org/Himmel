#!/usr/bin/env bash
# The command for `before-after run` on a change of the web pages: pictures of the named pages, wide and on a phone,
# filled with made-up data. docs/internals/pr-evidence.md says how to start it.
# usage: record-pages.sh <page>...    such as: record-pages.sh config 'status?view=workflow'
# `fleet` and `fleet?tab=trends` are the Fleet page; `plain:health` is Health as an install without the operator's view shows it.
set -uo pipefail
[ $# -gt 0 ] || { sed -n 4p "$0" >&2; exit 2; }
: "${BEFORE_AFTER_OUT:?start it with before-after run}"
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
if ! command -v bun >/dev/null; then
  npm install --silent --prefix "$HOME/bun" "bun@$(cat ../../../../.bun-version)" || exit 1
  export PATH="$HOME/bun/node_modules/.bin:$PATH"
fi
bun install --frozen-lockfile || exit 1
case " $*" in *" fleet"*) (cd ../../agui-web && bun install --frozen-lockfile && bun run build) || exit 1 ;; esac
if [ -x /usr/bin/chromium ]; then export CHROMIUM=/usr/bin/chromium; else ./node_modules/.bin/playwright install chromium || exit 1; fi
RECORD_PAGES="$(printf '%s\n' "$@")" ./node_modules/.bin/playwright test -c playwright.record.config.ts record-pages
