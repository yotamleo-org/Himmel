#!/usr/bin/env bash
here="$(cd "$(dirname "$0")" && pwd)"
if [ ! -f "$here/../../marketplace/plugins/himmel-ops/hooks/block-token-shaped-web-query.sh" ] || [ ! -r "$here/../../marketplace/plugins/himmel-ops/hooks/block-token-shaped-web-query.sh" ]; then
    printf 'block-token-shaped-web-query: the rule file under marketplace/plugins/himmel-ops/hooks is missing or unreadable; the search is refused\n' >&2
    exit 2
fi
. "$here/../../marketplace/plugins/himmel-ops/hooks/block-token-shaped-web-query.sh"
