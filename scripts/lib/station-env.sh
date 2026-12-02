#!/usr/bin/env bash
# Usage:
#   station-env.sh keys                 the station key set, on one line
#   station-env.sh write [--except KEY]... <local file>
#                                       set .env.<KEY> in <local file> to the value himmel.conf gives it
#                                       (load_dotenv --no-env); a key himmel.conf leaves unset is not
#                                       touched; an --except key is removed from <local file>, so it
#                                       never shadows the project's choice. HANDOVER_DIR is excepted
#                                       when the project's own .env sets it (its /handover-setup choice)
#   station-env.sh check <local file>   exit 1 naming the first key whose copy differs from himmel.conf
#                                       (a HANDOVER_DIR the project's own .env sets is not checked)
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
  for k in "$(_himmel_config_dir)/himmel.conf.local" "$(_himmel_profile_conf)" "$(_himmel_config_dir)/himmel.conf"; do
    [ -z "$k" ] || [ ! -e "$k" ] || [ -r "$k" ] || die "$k is unreadable -- the station keys cannot be read"
  done
  # shellcheck disable=SC2086 # the key list is one word per key
  load_dotenv --no-env $STATION_ENV_KEYS
  local args=()
  for k in $STATION_ENV_KEYS; do
    [ -n "${!k:-}" ] && args+=(--arg "$k" "${!k}")
  done
  jq -nc '$ARGS.named' ${args[@]+"${args[@]}"}
}

project_excepts() {
  local penv
  penv="$(dirname "$(dirname "$2")")/.env"
  if [ -f "$penv" ] && grep -qE '^[[:space:]]*HANDOVER_DIR=' "$penv"; then
    jq -nc --argjson e "$1" '$e + ["HANDOVER_DIR"]'
  else
    printf '%s' "$1"
  fi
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
    shift
    command -v jq >/dev/null 2>&1 || die "jq required"
    except='[]'
    while [ "${1:-}" = "--except" ]; do
      [ "$#" -ge 2 ] || die "usage: write [--except KEY]... <local file>"
      case " $STATION_ENV_KEYS " in *" $2 "*) ;; *) die "--except $2 is not a station key ($STATION_ENV_KEYS)" ;; esac
      except=$(jq -nc --argjson e "$except" --arg k "$2" '$e + [$k]'); shift 2
    done
    [ "$#" -eq 1 ] || die "usage: write [--except KEY]... <local file>"
    f="$1"
    [ ! -L "$f" ] && [ ! -d "$f" ] || die "$f is a symlink or a folder -- nothing written through it"
    [ ! -L "$(dirname "$f")" ] || die "$(dirname "$f") is a symlink -- nothing written through it"
    except=$(project_excepts "$except" "$f") || die "cannot read the --except keys"
    vals=$(conf_values) || exit 2
    cur=$(read_local "$f") || exit 2
    out=$(jq -n --argjson c "$cur" --argjson v "$vals" --argjson e "$except" '
      ($v | with_entries(select(.key as $k | $e | index($k) | not))) as $w
      | $c | if (.env | type) == "object" or ($w != {}) then
          .env = (((.env // {}) | with_entries(select(.key as $k | ($e | index($k)) == null))) + $w)
          | if .env == {} then del(.env) else . end
        else . end') || die "cannot merge into $f"
    [ "$(printf '%s' "$out" | jq -cS .)" != "$(printf '%s' "$cur" | jq -cS .)" ] || exit 0
    mkdir -p "$(dirname "$f")" || die "cannot create the folder of $f"
    tmp=$(mktemp "$f.stationenv.XXXXXX") || die "mktemp beside $f"
    if [ -f "$f" ]; then cp -p "$f" "$tmp" || { rm -f "$tmp"; die "cannot copy $f"; }; fi
    now=$(read_local "$f") || { rm -f "$tmp"; exit 2; }
    [ "$(printf '%s' "$now" | jq -cS .)" = "$(printf '%s' "$cur" | jq -cS .)" ] || { rm -f "$tmp"; die "$f changed while writing -- re-run"; }
    # prim-ok: the temp is a sibling of the target, so the rename is atomic
    if ! { printf '%s\n' "$out" > "$tmp" && mv "$tmp" "$f"; }; then
      rm -f "$tmp"
      die "cannot write $f"
    fi
    echo "  station keys from himmel.conf -> $f" >&2 ;;
  check)
    [ "$#" -eq 2 ] || die "usage: check <local file>"
    command -v jq >/dev/null 2>&1 || die "jq required"
    except=$(project_excepts '[]' "$2") || die "cannot read the project's own .env"
    vals=$(conf_values) || exit 2
    cur=$(read_local "$2") || exit 2
    shadow=$(jq -nr --argjson c "$cur" --argjson e "$except" '[$e[] | select(($c.env[.]? // null) != null)] | first // empty') \
      || die "cannot read $2"
    [ -z "$shadow" ] || { echo "$shadow shadows the project's own choice: re-run adopt" >&2; exit 1; }
    bad=$(jq -nr --argjson c "$cur" --argjson v "$vals" --argjson e "$except" --arg order "$STATION_ENV_KEYS" '
      [$order | split(" ")[] | select(. as $k | ($e | index($k)) == null and $v[$k] != null and ($c.env[$k]? // null) != $v[$k])] | first // empty') \
      || die "cannot read $2"
    [ -z "$bad" ] || { echo "$bad differs from himmel.conf: re-run adopt" >&2; exit 1; } ;;
  *)
    die "usage: keys | write [--except KEY]... <local file> | check <local file>" ;;
esac
