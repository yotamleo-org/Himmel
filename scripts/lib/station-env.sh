#!/usr/bin/env bash
# Usage:
#   station-env.sh keys                 the station key set, on one line
#   station-env.sh write <local file>   set .env.<KEY> in <local file> to the value himmel.conf gives it
#                                       (load_dotenv --no-env); a key himmel.conf leaves unset is not touched
#   station-env.sh check <local file>   exit 1 naming the first key whose copy differs from himmel.conf
# The station keys live in himmel.conf; a project's gitignored local settings file carries a copy, so
# a session there gets them without the user layer. An adopter's copy needs only `keys`.
set -uo pipefail

STATION_ENV_KEYS="HIMMEL_REPO LUNA_VAULT_PATH HANDOVER_DIR"

die() { echo "station-env: $1" >&2; exit 2; }

conf_values() {
  local lib k
  lib="$(dirname "${BASH_SOURCE[0]}")/load-dotenv.sh"
  [ -f "$lib" ] || die "no load-dotenv.sh beside $0"
  # shellcheck source=load-dotenv.sh
  . "$lib"
  # shellcheck disable=SC2086 # the key list is one word per key
  load_dotenv --no-env $STATION_ENV_KEYS
  local args=()
  for k in $STATION_ENV_KEYS; do
    [ -n "${!k:-}" ] && args+=(--arg "$k" "${!k}")
  done
  jq -nc '$ARGS.named' ${args[@]+"${args[@]}"}
}

read_local() {
  local c=""
  if [ -f "$1" ]; then
    c=$(cat "$1") || die "cannot read $1" # read-sink-ok: a project's settings.local.json
  fi
  [ -n "$(printf '%s' "$c" | tr -d '[:space:]')" ] || c='{}'
  printf '%s' "$c" | jq -ce 'select(type == "object")' 2>/dev/null || die "$1 is not a JSON object -- left as it is"
}

case "${1:-}" in
  keys)
    [ "$#" -eq 1 ] || die "usage: keys"
    echo "$STATION_ENV_KEYS" ;;
  write)
    [ "$#" -eq 2 ] || die "usage: write <local file>"
    f="$2"
    command -v jq >/dev/null 2>&1 || die "jq required"
    [ ! -L "$f" ] && [ ! -d "$f" ] || die "$f is a symlink or a folder -- nothing written through it"
    [ ! -L "$(dirname "$f")" ] || die "$(dirname "$f") is a symlink -- nothing written through it"
    vals=$(conf_values) || exit 2
    [ "$vals" != "{}" ] || exit 0
    cur=$(read_local "$f") || exit 2
    out=$(jq -n --argjson c "$cur" --argjson v "$vals" '$c | .env = ((.env // {}) + $v)') || die "cannot merge into $f"
    [ "$(printf '%s' "$out" | jq -cS .)" != "$(printf '%s' "$cur" | jq -cS .)" ] || exit 0
    mkdir -p "$(dirname "$f")" || die "cannot create the folder of $f"
    tmp=$(mktemp "$f.stationenv.XXXXXX") || die "mktemp beside $f"
    if [ -f "$f" ]; then cp -p "$f" "$tmp" || { rm -f "$tmp"; die "cannot copy $f"; }; fi
    # prim-ok: the temp is a sibling of the target, so the rename is atomic
    if ! { printf '%s\n' "$out" > "$tmp" && mv "$tmp" "$f"; }; then
      rm -f "$tmp"
      die "cannot write $f"
    fi
    echo "  station keys from himmel.conf -> $f" >&2 ;;
  check)
    [ "$#" -eq 2 ] || die "usage: check <local file>"
    command -v jq >/dev/null 2>&1 || die "jq required"
    vals=$(conf_values) || exit 2
    cur=$(read_local "$2") || exit 2
    bad=$(jq -nr --argjson c "$cur" --argjson v "$vals" --arg order "$STATION_ENV_KEYS" '
      [$order | split(" ")[] | select($v[.] != null and ($c.env[.]? // null) != $v[.])] | first // empty') \
      || die "cannot read $2"
    [ -z "$bad" ] || { echo "$bad differs from himmel.conf: re-run adopt" >&2; exit 1; } ;;
  *)
    die "usage: keys | write <local file> | check <local file>" ;;
esac
