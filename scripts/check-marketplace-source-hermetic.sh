#!/usr/bin/env bash
# Hermetic marketplace-source guard: every plugin id that
# install-plugins.sh actually INSTALLS on a fresh machine —
# enabledPlugins entries with value === true (the ALWAYS tier) UNION every
set -euo pipefail

TEMPLATE_JSON="${HIMMEL_SETTINGS_TEMPLATE:-docs/setup/settings-template.json}"
DEPTH_CAP=3

command -v jq >/dev/null 2>&1 || { echo "marketplace-source-hermetic: jq not on PATH — skipping"; exit 0; }

[ -f "$TEMPLATE_JSON" ] || { echo "marketplace-source-hermetic: $TEMPLATE_JSON missing — skipping"; exit 0; }
if [ ! -r "$TEMPLATE_JSON" ]; then
  echo "ERR marketplace-source-hermetic: $TEMPLATE_JSON exists but is unreadable — refusing to skip (fail-closed)." >&2
  exit 1
fi

if [ -z "${HIMMEL_PATH_ROOT:-}" ]; then
  tmpl_dir="$(dirname -- "$TEMPLATE_JSON")"
  HIMMEL_PATH_ROOT="$(cd -- "$tmpl_dir/../.." 2>/dev/null && pwd || printf '%s' "$tmpl_dir/../..")"
fi

resolve_dir_path() {
  local base="$1" p="$2"
  case "$p" in
    "<himmel-path>"*) p="${HIMMEL_PATH_ROOT}${p#<himmel-path>}" ;;
  esac
  case "$p" in
    /*|[A-Za-z]:[/\\]*) : ;;
    *) p="$base/$p" ;;
  esac
  (cd -- "$p" 2>/dev/null && pwd) || printf '%s' "$p"
}

bad=""
clean_dirs=""

check_marketplace_dir() {
  local dir="$1" depth="$2" label="$3" ancestors="$4" mpjson mp_extract mp_err jq_rc
  case " $ancestors " in
    *" $dir "*)
      bad="$bad  $label (self-referential directory-sourced marketplace at \"$dir\")
"
      return
      ;;
  esac
  if [ "$depth" -gt "$DEPTH_CAP" ]; then
    bad="$bad  $label (nested directory-sourced marketplace exceeds depth cap $DEPTH_CAP at \"$dir\")
"
    return
  fi

  mpjson="$dir/.claude-plugin/marketplace.json"
  if [ ! -e "$mpjson" ]; then
    bad="$bad  $label (marketplace.json missing at \"$mpjson\")
"
    return
  fi
  if [ ! -r "$mpjson" ]; then
    bad="$bad  $label (marketplace.json at \"$mpjson\" exists but is unreadable)
"
    return
  fi
  if ! jq -e '.plugins | type == "array"' "$mpjson" >/dev/null 2>&1; then
    bad="$bad  $label (marketplace.json at \"$mpjson\" is unparsable or missing a .plugins array)
"
    return
  fi

  mp_extract="$(mktemp)" || { bad="$bad  $label (mktemp failed while extracting marketplace.json plugins)
"; return; }
  mp_err="$(mktemp)" || { rm -f "$mp_extract"; bad="$bad  $label (mktemp failed while extracting marketplace.json plugins)
"; return; }
  jq_rc=0
  jq -j '
    .plugins[]
    | if type != "object" then
        "<non-object plugins[] entry>", "\u0000", "NON-OBJECT", "\u0000", "plugins[] entry is not an object", "\u0000"
      else
        (.name as $n
        | (if (.source | type) == "string" then "STRING" else (.source.source // "MISSING") end) as $t
        | (if (.source | type) == "string" then .source else (.source.url // .source.path // "MISSING") end) as $d
        | if ((($n | tostring) + ($t | tostring) + ($d | tostring)) | test("\u0000")) then
            ($n | gsub("\u0000"; "\ufffd")), "\u0000", "NUL-REJECTED", "\u0000", "embedded NUL byte in plugin name/source", "\u0000"
          else
            $n, "\u0000", $t, "\u0000", $d, "\u0000"
          end)
      end
  ' "$mpjson" >"$mp_extract" 2>"$mp_err" || jq_rc=$?
  if [ "$jq_rc" -ne 0 ]; then
    bad="$bad  $label (marketplace.json extraction failed (jq rc=$jq_rc): $(head -n1 -- "$mp_err" 2>/dev/null))
"
    rm -f "$mp_extract" "$mp_err"
    return
  fi
  rm -f "$mp_err"

  while IFS= read -r -d '' pname && IFS= read -r -d '' ptype && IFS= read -r -d '' pdetail; do
    [ -z "$pname" ] && continue
    case "$ptype" in
      NON-OBJECT)
        bad="$bad  $label > $pname ($pdetail)
"
        ;;
      STRING)
        pdetail_norm=${pdetail//\\//}
        case "$pdetail" in
          *://*)
            bad="$bad  $label > $pname (source: STRING, but value is a URL, not a relative path: $pdetail)
"
            ;;
          *@*:*)
            bad="$bad  $label > $pname (source: STRING, but value is an scp-style SSH spec, not a relative path: $pdetail)
"
            ;;
          *)
            case "$pdetail_norm" in
              /*|[A-Za-z]:/*)
                bad="$bad  $label > $pname (source: STRING, but value is an absolute path, not a relative path: $pdetail)
"
                ;;
              ..|../*|*/../*|*/..)
                bad="$bad  $label > $pname (source: STRING, but value escapes the marketplace tree via a \"..\" path segment, not a relative path: $pdetail)
"
                ;;
              *) ;;
            esac
            ;;
        esac
        ;;
      directory)
        check_marketplace_dir "$(resolve_dir_path "$dir" "$pdetail")" "$((depth + 1))" "$label > $pname" "$ancestors $dir"
        ;;
      url|git-subdir)
        case "$pdetail" in
          https://*) ;;
          *)
            bad="$bad  $label > $pname (source: $ptype, but url is not HTTPS: $pdetail)
"
            ;;
        esac
        ;;
      *)
        bad="$bad  $label > $pname (source: $ptype)
"
        ;;
    esac
  done < <(tr -d '\r' <"$mp_extract")
  rm -f "$mp_extract"
}

specs="$(jq -r '
  ((.enabledPlugins // {}) | to_entries[] | select(.value == true) | .key),
  ((.onDemandPlugins // {}) | keys[])
' "$TEMPLATE_JSON" | sort -u | tr -d '\r')"
while IFS= read -r spec; do
  [ -z "$spec" ] && continue
  market="${spec##*@}"
  [ "$market" = "claude-plugins-official" ] && continue
  src_type="$(jq -r --arg m "$market" '(.extraKnownMarketplaces[$m].source.source // "MISSING")' "$TEMPLATE_JSON" | tr -d '\r')"
  case "$src_type" in
    directory)
      src_path="$(jq -r --arg m "$market" '(.extraKnownMarketplaces[$m].source.path // "MISSING")' "$TEMPLATE_JSON" | tr -d '\r')"
      src_dir="$(resolve_dir_path "$HIMMEL_PATH_ROOT" "$src_path")"
      grep -Fxq -- "$src_dir" <<<"$clean_dirs" && continue
      bad_before="$bad"
      check_marketplace_dir "$src_dir" 1 "$spec" ""
      [ "$bad" != "$bad_before" ] || clean_dirs="$clean_dirs$src_dir"$'\n'
      ;;
    url)
      src_url="$(jq -r --arg m "$market" '(.extraKnownMarketplaces[$m].source.url // "MISSING")' "$TEMPLATE_JSON" | tr -d '\r')"
      case "$src_url" in
        https://*) ;;
        *)
          bad="$bad  $spec (marketplace \"$market\" source: url, but url is not HTTPS: $src_url)
"
          ;;
      esac
      ;;
    *)
      bad="$bad  $spec (marketplace \"$market\" source: $src_type)
"
      ;;
  esac
done <<EOF
$specs
EOF

if [ -n "$bad" ]; then
  echo "ERR marketplace-source-hermetic: enabledPlugins entries whose marketplace does not resolve to a url/directory source:" >&2
  printf '%s' "$bad" >&2
  echo "    A \"github\" (owner/repo shorthand) source clones over SSH and fails host-key" >&2
  echo "    verification on a fresh guest with no known_hosts entry and no SSH key." >&2
  echo "    Use an explicit HTTPS url source (see claude-obsidian / himmel's own" >&2
  echo "    marketplace in marketplace/.claude-plugin/marketplace.json), or a local directory source." >&2
  exit 1
fi

echo "marketplace-source-hermetic: all enabledPlugins entries resolve to a url or directory marketplace source"
