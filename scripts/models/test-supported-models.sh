#!/usr/bin/env bash
# selector: tree-scan
# Cross-registry integrity suite for scripts/models/supported-models.json.
# Usage: bash scripts/models/test-supported-models.sh [TREE]
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
REAL="$(cd "$HERE/../.." && pwd -P)"
TREE="${1:-$REAL}"
LIST="$TREE/scripts/models/supported-models.json"
LANES="$TREE/scripts/lanes/lanes.json"
CRITICS="$TREE/scripts/handover/critics.json"
ROUTING="$TREE/scripts/lanes/routing-table.json"
READER_CJS="$REAL/scripts/lib/supported-models.cjs"
PRICE_SCRIPT="$TREE/scripts/lanes/model-price.mjs"

unset SUPPORTED_MODEL_OK SUPPORTED_MODELS_FILE

fail=0
pass=0
bad() { printf 'FAIL %s\n' "$1"; fail=$((fail + 1)); }
ok() { pass=$((pass + 1)); }
finish() {
  printf '%d passed, %d failed\n' "$pass" "$fail"
  [ "$fail" -eq 0 ]
  exit
}
report() {
  local line
  if [ -z "$2" ]; then ok; return; fi
  while IFS= read -r line; do
    [ -n "$line" ] && bad "$1: $line"
  done <<< "$2"
}

# shellcheck source=scripts/lib/resolve-node.sh
. "$REAL/scripts/lib/resolve-node.sh" || { bad "resolve-node.sh does not source"; finish; }
NODE_BIN="$(resolve_node)" || { bad "node runtime not found"; finish; }
# shellcheck source=scripts/lib/current-models.sh
. "$REAL/scripts/lib/current-models.sh" || { bad "current-models.sh does not source"; finish; }
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$REAL/scripts/lib/himmel-tmp.sh" || { bad "himmel-tmp.sh does not source"; finish; }

for f in "$LIST" "$LANES" "$CRITICS" "$ROUTING"; do
  jq -e -s 'length == 1 and (.[0] | type == "object")' "$f" > /dev/null 2>&1 || { bad "${f#"$TREE"/} is missing or malformed"; finish; }
done
[ -f "$PRICE_SCRIPT" ] || { bad "scripts/lanes/model-price.mjs is missing in $TREE"; finish; }

out="$(jq -r '
  def ver_ok: . == null or (type == "string" and test("^[0-9]{1,5}([.][0-9]{1,5})?$"));
  def v: split(".") | [(.[0] | tonumber), ((.[1] // "0") | tonumber)];
  def top_extra: keys - ["version", "updated", "family_defaults", "models", "bands", "lines", "family_patterns"];
  (if (top_extra | length) > 0 then "unknown top-level keys: \(top_extra | join(","))" else empty end),
  (if .version != 1 then "version must be 1" else empty end),
  (if (.updated | type) != "string" or (.updated | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$") | not) then "updated must be YYYY-MM-DD" else empty end),
  (if (.family_defaults | type) != "object" then "family_defaults must be an object" else empty end),
  (if (.models | type) != "array" or (.models | length) == 0 then "models must be a non-empty array" else empty end),
  (if (.models | type) == "array" then
    (.models | to_entries[] | .key as $i | .value as $m
      | ($m | keys - ["id", "family", "line", "version", "status", "lanes", "provider_slugs", "context_window", "priced", "rank"]) as $ex
      | (if ($ex | length) > 0 then "models[\($i)] unknown keys: \($ex | join(","))" else empty end),
        (if ($m.id | type) != "string" or $m.id == "" then "models[\($i)] missing id" else empty end),
        (if ($m.family | type) != "string" or $m.family == "" then "models[\($i)] missing family" else empty end),
        (if ($m.line | type) != "string" or $m.line == "" then "models[\($i)] missing line" else empty end),
        (if ($m.version | ver_ok | not) then "\($m.id // $i): malformed version" else empty end),
        (if ($m.status | IN("current", "selectable") | not) then "\($m.id // $i): invalid status \($m.status)" else empty end),
        (if $m.lanes != null and (($m.lanes | type) != "array" or ($m.lanes | length) == 0 or (all($m.lanes[]; type == "string" and . != "") | not)) then "\($m.id // $i): invalid lanes" else empty end),
        (if $m.priced != null and ($m.priced | type) != "boolean" then "\($m.id // $i): priced must be boolean" else empty end),
        (if $m.context_window != null and (($m.context_window | type) != "number" or $m.context_window < 1 or ($m.context_window | floor) != $m.context_window) then "\($m.id // $i): context_window must be a positive integer" else empty end),
        (if $m.provider_slugs != null and (($m.provider_slugs | type) != "object" or (all($m.provider_slugs[]; type == "string" and . != "") | not)) then "\($m.id // $i): invalid provider_slugs" else empty end)),
    ([.models[].id] | group_by(.)[] | select(length > 1) | "duplicate id: \(.[0])"),
    ([.models[] | (.provider_slugs // {}) | to_entries[] | (.value | ascii_downcase)] | group_by(.)[] | select(length > 1) | "duplicate provider_slug: \(.[0])"),
    (.models | group_by(.line)[] | . as $grp | $grp[0].line as $line
      | ([ $grp[] | select(.status == "current") ]) as $curs
      | (if ($curs | length) > 1 then "line \($line) has \($curs | length) current models" else empty end),
        (if ($curs | length) == 1 and $curs[0].version != null then
          ($curs[0].version | v) as $cv
          | $grp[] | select(.version != null and ((.version | v) > $cv))
          | "line \($line): selectable \(.id) (\(.version)) outranks current \($curs[0].id) (\($curs[0].version))"
        else empty end)),
    (. as $root
      | (.family_defaults | to_entries[] | .key as $fam | .value as $tid
         | ([$root.models[] | select(.id == $tid)] | .[0]) as $hit
         | if $hit == null then "family_defaults.\($fam) targets missing model \($tid)"
           elif $hit.status != "current" then "family_defaults.\($fam) targets non-current model \($tid)"
           elif $hit.family != $fam then "family_defaults.\($fam) targets wrong family \($hit.family)"
           elif $hit.lanes != null then "family_defaults.\($fam) targets lane-restricted model \($tid)"
           else empty end),
        ([.models[].family] | unique[] | select($root.family_defaults[.] == null) | "family \(.) missing from family_defaults"))
  else empty end),
    ((.lines // {}) as $lines | [.models[].line] | unique[] | select($lines[.] == null) | "line \(.) has no entry in lines")
' "$LIST" 2>&1)"
report "schema" "$out"

if reader_out="$(SUPPORTED_MODELS_FILE="$LIST" "$NODE_BIN" "$READER_CJS" list --aliases "$ROUTING" 2>&1)" && [ -n "$reader_out" ]; then
  ok
else
  bad "reader load: $reader_out"
fi

if ! id_ver_rows="$(jq -r '.models[] | "\(.id)\t\(.version // "null")"' "$LIST" 2>&1)" || [ -z "$id_ver_rows" ]; then
  bad "id-version: failed to read models from $LIST"
else
  out="$(while IFS=$'\t' read -r id ver; do
    [ -n "$id" ] || continue
    case "$id" in
      (claude-*|gpt-*)
        parsed="$(printf '%s\n' "$id" | current_models_versions | awk -F '\t' 'NR == 1 { print $3, $4 }')"
        if [ "$ver" = "null" ]; then
          if [ -n "$parsed" ]; then
            printf '%s: versioned id has null version field\n' "$id"
          fi
          continue
        fi
        if [ -z "$parsed" ]; then
          printf '%s: current_models_versions did not parse version\n' "$id"
          continue
        fi
        vmaj="${ver%%.*}"
        case "$ver" in (*.*) vmin="${ver#*.}" ;; (*) vmin=0 ;; esac
        read -r pmaj pmin <<< "$parsed"
        if [ "$((10#$pmaj))" -ne "$((10#$vmaj))" ] || [ "$((10#$pmin))" -ne "$((10#$vmin))" ]; then
          printf '%s: id version %s.%s disagrees with version field %s\n' "$id" "$pmaj" "$pmin" "$ver"
        fi ;;
      (gemini-*)
        gver="${id#gemini-}"
        gver="${gver%%-*}"
        case "$gver" in
          ([0-9]*)
            if [ "$ver" = "null" ]; then
              printf '%s: versioned id has null version field\n' "$id"
              continue
            fi
            vmaj="${ver%%.*}"
            case "$ver" in (*.*) vmin="${ver#*.}" ;; (*) vmin=0 ;; esac
            gmaj="${gver%%.*}"
            case "$gver" in (*.*) gmin="${gver#*.}" ;; (*) gmin=0 ;; esac
            if [ "$((10#$gmaj))" -ne "$((10#$vmaj))" ] || [ "$((10#$gmin))" -ne "$((10#$vmin))" ]; then
              printf '%s: id version %s.%s disagrees with version field %s\n' "$id" "$gmaj" "$gmin" "$ver"
            fi ;;
          (*)
            if [ "$ver" != "null" ]; then
              printf '%s: non-versioned id disagrees with version field %s\n' "$id" "$ver"
            fi ;;
        esac ;;
    esac
  done <<< "$id_ver_rows" 2>&1)"
  report "id-version" "$out"
fi

out="$(jq -r --slurpfile sm "$LIST" '
  ($sm[0].models | map({(.id): .}) | add) as $map
  | .lanes[] | .id as $lane
  | ((.models // [])[] | .id | select(. != null) | {lane: $lane, id: ., field: "models[].id"}),
    (if .profileDefaultModel then {lane: $lane, id: .profileDefaultModel, field: "profileDefaultModel"} else empty end)
  | . as $ref
  | ($map[$ref.id]) as $hit
  | if $hit == null then "lane \($ref.lane) (\($ref.field)) names unsupported model \($ref.id)"
    elif ($hit.lanes != null and (($hit.lanes | index($ref.lane)) == null)) then "lane \($ref.lane) (\($ref.field)) uses lane-restricted model \($ref.id)"
    else empty end
' "$LANES" 2>&1)"
report "lanes.json" "$out"

out="$(jq -r --slurpfile sm "$LIST" '
  ($sm[0].models | map({(.id): .}) | add) as $map
  | (if .claude_floor.model then [{slot: "claude_floor", id: .claude_floor.model, provider: (.claude_floor.provider // "")}] else [] end)
    + [(.panel // [])[] | select(.model != null and .model != "") | {slot: (.slug // "panel"), id: .model, provider: (.provider // "")}]
  | .[] | . as $ref
  | ($map[$ref.id]) as $hit
  | if $hit == null then "slot \($ref.slot) names unsupported model \($ref.id)"
    elif ($hit.lanes != null and (($ref.provider | type) != "string" or ($hit.lanes | any(. == $ref.provider) | not))) then "slot \($ref.slot) uses lane-restricted model \($ref.id)"
    else empty end
' "$CRITICS" 2>&1)"
report "critics.json" "$out"

out="$(jq -r --slurpfile sm "$LIST" '
  ($sm[0].models | map({(.id): .}) | add) as $map
  | (.alias // {}) | to_entries[] | .key as $k | .value as $id
  | ($map[$id]) as $hit
  | if $hit == null then "alias \($k) targets unsupported model \($id)"
    elif $hit.status != "current" then "alias \($k) targets non-current model \($id)"
    elif $hit.lanes != null then "alias \($k) targets lane-restricted model \($id)"
    else empty end
' "$ROUTING" 2>&1)"
report "routing-table.json" "$out"

if ! priced_ids="$(jq -r '.models[] | select(.priced != false) | .id' "$LIST" 2>&1)"; then
  bad "model-price: jq failed reading priced models: $priced_ids"
else
  out="$(while IFS= read -r id; do
    [ -n "$id" ] || continue
    if ! "$NODE_BIN" "$PRICE_SCRIPT" call --model "$id" --input 1 >/dev/null 2>&1; then
      printf '%s is unpriced in model-prices.tsv\n' "$id"
    fi
  done <<< "$priced_ids" 2>&1)"
  report "model-price" "$out"
fi

scan_dir="$(himmel_tmp_mkdir supported-models-scan)" || { bad "one-reader: himmel_tmp_mkdir failed"; finish; }
scan_tmp="$scan_dir/files.nul"
tmp=""
trap 'rm -rf "$scan_dir" "$tmp"' EXIT
if [ "$#" -eq 0 ]; then
  git -C "$TREE" ls-files -z -- '*.sh' '*.mjs' '*.ts' '*.js' '*.py' '*.cjs' > "$scan_tmp" 2>/dev/null
  scan_rc=$?
else
  (cd "$TREE" && find . -type f \( -name '*.sh' -o -name '*.mjs' -o -name '*.ts' -o -name '*.js' -o -name '*.py' -o -name '*.cjs' \) -print0) > "$scan_tmp" 2>/dev/null
  scan_rc=$?
fi
if [ "$scan_rc" -ne 0 ] || [ ! -s "$scan_tmp" ]; then
  rm -rf "$scan_dir"
  bad "one-reader: file scan failed or returned empty (rc=$scan_rc)"
else
  out=""
  scanned_count=0
  while IFS= read -r -d '' f; do
    f="${f#./}"
    [ -n "$f" ] || continue
    case "$f" in
      scripts/lib/supported-models.cjs) continue ;;
      test-*|*/test-*|*.test.*) continue ;;
    esac
    scanned_count=$((scanned_count + 1))
    if [ "$f" = scripts/cr/pr-check-context.sh ]; then
      if body="$(sed -E \
        -e "/^cr_guarded=\"scripts\/cr /,/\"\$/{/^(scripts\/[^ ]+ )*scripts\/models\/supported-models\.json( scripts\/[^ ]+)*\$/s#scripts/models/supported-models\.json##;}" \
        -e "/^cr_pathspecs=\(':\(top\)scripts\/cr\/' /,/\)\$/{/^ *(':\(top\)scripts\/[^' ]+' )*':\(top\)scripts\/models\/supported-models\.json'( ':\(top\)scripts\/[^' ]+')*( \\\\)?\$/s#':\(top\)scripts/models/supported-models\.json'##;}" \
        "$TREE/$f" 2>/dev/null)"; then
        grep -q -F 'supported-models.json' <<< "$body"
        g_rc=$?
      else
        g_rc=2
      fi
    else
      grep -q -F 'supported-models.json' "$TREE/$f" 2>/dev/null
      g_rc=$?
    fi
    if [ "$g_rc" -eq 0 ]; then
      out="$out${out:+
}$f names supported-models.json outside scripts/lib/supported-models.cjs"
    elif [ "$g_rc" -ne 1 ]; then
      out="$out${out:+
}$f could not be read by grep (rc=$g_rc)"
    fi
  done < "$scan_tmp"
  rm -rf "$scan_dir"
  if [ "$scanned_count" -eq 0 ]; then
    bad "one-reader: scanned 0 non-test code files"
  else
    report "one-reader" "$out"
  fi
fi

[ "$#" -eq 0 ] || finish
[ "$fail" -eq 0 ] || finish

tmp="$(himmel_tmp_mkdir supported-models-test)" || exit 1

base="$tmp/base"
for rel in \
  scripts/models/supported-models.json \
  scripts/lanes/lanes.json \
  scripts/handover/critics.json \
  scripts/lanes/routing-table.json \
  scripts/lanes/model-price.mjs \
  scripts/lanes/lib/model-prices.tsv \
  scripts/lib/is-main.mjs \
  scripts/lib/supported-models.cjs \
  scripts/lib/supported-models.sh \
  scripts/lib/resolve-node.sh; do
  mkdir -p "$base/$(dirname "$rel")" || { bad "fixture mkdir failed"; finish; }
  cp "$REAL/$rel" "$base/$rel" || { bad "fixture copy failed: $rel"; finish; }
done
mkdir -p "$base/docs" "$base/scripts/ci"
printf 'Refers to scripts/models/supported-models.json\n' > "$base/docs/note.md"
printf '^scripts/models/supported-models\\.json$\n' > "$base/scripts/ci/ci-trust-paths.txt"

fresh() { rm -rf "${tmp:?}/root" && cp -R "$base" "$tmp/root"; }
edit() {
  if ! jq "$2" "$tmp/root/$1" > "$tmp/edit.json" || ! mv "$tmp/edit.json" "$tmp/root/$1"; then
    bad "fixture edit failed: $1"
  fi
}
rejects() {
  local got
  if got="$(bash "$0" "$tmp/root" 2>&1)"; then bad "$1: suite passed"; return; fi
  case "$got" in *"$2"*) ok ;; *) bad "$1: [$2] not in output: $got" ;; esac
}
accepts() {
  local got
  if got="$(bash "$0" "$tmp/root" 2>&1)"; then ok; else bad "$1: $got"; fi
}

SM=scripts/models/supported-models.json
LN=scripts/lanes/lanes.json
CR=scripts/handover/critics.json
RT=scripts/lanes/routing-table.json

fresh
accepts "unedited fixture (with historical model-prices.tsv, coderabbit, and .md/.txt mentions) passes"

fresh
edit "$LN" '(.lanes[] | select(.id == "codex-t3") | .models) += [{id: "gpt-5.6-sol", model_class: "none", efforts: ["low"]}]'
rejects "R3a lanes.json with gpt-5.6-sol fails" "gpt-5.6-sol"

fresh
edit "$CR" '.panel[0].model = "gpt-5.5"'
rejects "R3b critics.json with gpt-5.5 fails" "gpt-5.5"

fresh
edit "$CR" '.claude_floor.model = "claude-fable-5-1"'
rejects "R3d critics.json claude_floor with openrouter-only fable-5-1 fails" "lane-restricted model claude-fable-5-1"

fresh
edit "$RT" '.alias.opus = "claude-opus-5"'
rejects "R3c routing-table.json alias targeting claude-opus-5 fails" "claude-opus-5"

fresh
edit "$SM" '.models |= map(select(.id != "gpt-6.1-terra"))'
rejects "R4a deleting gpt-6.1-terra fails cross-registry" "gpt-6.1-terra"

fresh
printf '#!/usr/bin/env bash\ncat scripts/models/supported-models.json\n' > "$tmp/root/scripts/lib/second-reader.sh"
rejects "R4b second .sh reader fails one-reader grep" "one-reader: scripts/lib/second-reader.sh"

guard_list() {
  mkdir -p "$tmp/root/scripts/cr" || bad "fixture mkdir failed"
  printf '%s\n' 'cr_guarded="scripts/cr scripts/lib' \
    'scripts/lanes/route.mjs scripts/models/supported-models.json' \
    'scripts/qmd/vocab-expand.py"' \
    "cr_pathspecs=(':(top)scripts/cr/' ':(top)scripts/lib/'" \
    "    ':(top)scripts/lanes/route.mjs' ':(top)scripts/models/supported-models.json'" \
    "    ':(top,exclude,glob)scripts/**/__pycache__/**')" \
    > "$tmp/root/scripts/cr/pr-check-context.sh"
}

fresh
guard_list
accepts "R4b2 guard-list entries in pr-check-context.sh pass"

fresh
guard_list
printf 'cat scripts/models/supported-models.json\n' >> "$tmp/root/scripts/cr/pr-check-context.sh"
rejects "R4b3 a reader in pr-check-context.sh still fails" "one-reader: scripts/cr/pr-check-context.sh"

fresh
guard_list
printf 'scripts/x.sh scripts/models/supported-models.json\n' >> "$tmp/root/scripts/cr/pr-check-context.sh"
rejects "R4b4 a path-only line outside the declarations fails" "one-reader: scripts/cr/pr-check-context.sh"

fresh
guard_list
printf "    ':(top)scripts/models/supported-models.json'\n" >> "$tmp/root/scripts/cr/pr-check-context.sh"
rejects "R4b5 a pathspec-only line outside the declarations fails" "one-reader: scripts/cr/pr-check-context.sh"

fresh
edit "$SM" '(.models[] | select(.id == "gpt-6.1-sol") | .status) = "current"'
rejects "R4c1 two current models in one line fails" "line gpt:sol has 2 current models"

fresh
edit "$SM" '(.models[] | select(.id == "claude-opus-5-5") | .version) = "5.4"'
rejects "R4c2 id/version mismatch fails" "claude-opus-5-5: id version 5.5 disagrees with version field 5.4"

fresh
edit "$SM" '(.models[] | select(.id == "gpt-6.2-sol") | .version) = null'
rejects "R4c5 null version on versioned id fails" "gpt-6.2-sol: versioned id has null version field"

fresh
edit "$SM" '.extra_key = 1'
rejects "R4c3 unknown top-level key fails closed" "unknown top-level keys: extra_key"

fresh
edit "$SM" 'del(.lines["gpt:sol"])'
rejects "R4d a model line missing from lines fails" "line gpt:sol has no entry in lines"

fresh
edit "$SM" '.models += [{id: "gpt-9.9-phantom", family: "gpt", line: "gpt:phantom", version: "9.9", status: "selectable"}]'
rejects "R4c4 unpriced model fails model-price check" "gpt-9.9-phantom is unpriced"

finish
