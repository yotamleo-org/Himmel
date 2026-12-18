#!/usr/bin/env bash
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

emit() { printf 'mode=%s family=%s\n' "$1" "$2"; exit 0; }

norm() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'; }

lib="$here/../lib/load-dotenv.sh"
[ -r "$lib" ] || emit none none
# shellcheck disable=SC1090
. "$lib" >/dev/null 2>&1 || emit none none
dir=$(_himmel_policy_dir) || { echo "single-family: cannot resolve the policy directory" >&2; exit 2; }
conf="$dir/config.json"
[ -L "$conf" ] && emit none none
[ -e "$conf" ] || emit none none
out=$(_himmel_policy_json "$conf" CR_FLOOR_FALLBACK CR_SINGLE_FAMILY) || { echo "single-family: $conf exists but its policy could not be read" >&2; exit 2; }

fallback=""
single=""
while IFS= read -r line; do
    case "$line" in
        CR_FLOOR_FALLBACK=*) fallback=$(norm "${line#CR_FLOOR_FALLBACK=}") ;;
        CR_SINGLE_FAMILY=*) single=$(norm "${line#CR_SINGLE_FAMILY=}") ;;
    esac
done <<EOT
$out
EOT

case "$single" in
    claude|gemini|codex) emit declared "$single" ;;
    ''|off) ;;
    *) emit invalid none ;;
esac

case "$fallback" in
    claude-only) emit fallback claude ;;
    gemini-only) emit declared gemini ;;
    codex-only) emit declared codex ;;
    ''|off) emit none none ;;
    *) emit invalid none ;;
esac
