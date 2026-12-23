#!/usr/bin/env bash
# egress-refresh.sh — guest root script run by the host loop after every boot; fills the himmel_egress allow-list sets.
# Any failure, or an empty /meta, exits non-zero so the host loop refuses to serve a job.
set -euo pipefail

BOOTSTRAP_HOST=api.github.com
MIRROR_HOSTS="archive.ubuntu.com security.ubuntu.com pypi.org files.pythonhosted.org registry.npmjs.org"

v4=""
v6=""
collect() {
    local a
    while IFS= read -r a; do
        case "$a" in
            '') ;;
            *:*) v6="$v6${v6:+, }$a" ;;
            [0-9]*.*) v4="$v4${v4:+, }$a" ;;
        esac
    done
}
resolve() { getent ahosts "$1" | awk '{ print $1 }' | sort -u; }
load() {
    [ -z "$v4" ] || nft add element inet himmel_egress allowed4 "{ $v4 }"
    [ -z "$v6" ] || nft add element inet himmel_egress allowed6 "{ $v6 }"
    v4=""; v6=""
}

addrs="$(resolve "$BOOTSTRAP_HOST")" || addrs=""
collect <<<"$addrs"
[ -n "$v4$v6" ] || { echo "egress-refresh: $BOOTSTRAP_HOST did not resolve" >&2; exit 1; }
load

meta="$(curl -fsS --max-time 30 "https://$BOOTSTRAP_HOST/meta")" || { echo "egress-refresh: could not fetch $BOOTSTRAP_HOST/meta" >&2; exit 1; }
ranges="$(printf '%s' "$meta" | jq -r '[.web, .api, .git, .packages, .actions] | map(. // []) | add | .[]')" \
    || { echo "egress-refresh: could not parse $BOOTSTRAP_HOST/meta" >&2; exit 1; }
collect <<<"$ranges"
[ -n "$v4$v6" ] || { echo "egress-refresh: /meta carried no ranges" >&2; exit 1; }
load

for h in $MIRROR_HOSTS; do
    addrs="$(resolve "$h")" && [ -n "$addrs" ] || { echo "egress-refresh: mirror host $h did not resolve" >&2; exit 1; }
    collect <<<"$addrs"
done
load
echo "egress-refresh: allow-list loaded"
