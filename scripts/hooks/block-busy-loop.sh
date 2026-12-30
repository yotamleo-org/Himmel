#!/usr/bin/env bash
here="$(cd "$(dirname "$0")" && pwd)"
[ -f "$here/../../marketplace/plugins/himmel-ops/hooks/block-busy-loop.sh" ] && [ -r "$here/../../marketplace/plugins/himmel-ops/hooks/block-busy-loop.sh" ] || exit 0
. "$here/../../marketplace/plugins/himmel-ops/hooks/block-busy-loop.sh"
