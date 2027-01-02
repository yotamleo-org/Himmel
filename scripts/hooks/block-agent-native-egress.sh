#!/usr/bin/env bash
# block-agent-native-egress.sh - the check of the himmel-ops plugin, for the program that looks for every check in this folder.
if [ -r "${BASH_SOURCE[0]%/*}/../../marketplace/plugins/himmel-ops/hooks/block-agent-native-egress.sh" ]; then
    . "${BASH_SOURCE[0]%/*}/../../marketplace/plugins/himmel-ops/hooks/block-agent-native-egress.sh"
fi
echo "block-agent-native-egress: the check in marketplace/plugins/himmel-ops/hooks did not run, so this call is refused" >&2
exit 2
