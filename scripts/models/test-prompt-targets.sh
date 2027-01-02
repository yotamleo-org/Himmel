#!/usr/bin/env bash
# selector: tree-scan
set -u

HERE="$(cd "$(dirname "$0")" && pwd -P)"
REAL="$(cd "$HERE/../.." && pwd -P)"
TREE="${1:-$REAL}"
RECORD="$TREE/scripts/models/prompt-targets.json"
SITES="$TREE/scripts/models/wording-sites.json"
LIST="$TREE/scripts/models/supported-models.json"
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
  while IFS= read -r line; do bad "$1: $line"; done <<< "$2"
}

# shellcheck source=scripts/lib/current-models.sh
. "$HERE/../lib/current-models.sh" || { bad "current-models.sh does not source"; finish; }

for f in "$RECORD" "$SITES" "$LIST"; do
  jq -e -s 'length == 1 and (.[0] | type == "object")' "$f" > /dev/null 2>&1 || { bad "${f#"$TREE"/} is missing or malformed"; finish; }
done

# shellcheck disable=SC2016
JQ='
def version: type == "string" and test("^[0-9]{1,5}([.][0-9]{1,5})?$");
def v: split(".") | [(.[0] | tonumber), ((.[1] // "0") | tonumber)];
def newest($sites; $f): [$sites[] | .guide | strings | split(" ") | select(.[0] == $f) | .[1]]
  | if length == 0 then null else max_by(v) end;
'

out="$(jq -r "$JQ"'
  if (.surfaces | type) != "array" or (.surfaces | length) == 0 or (.scan | type) != "array" or (.untuned | type) != "array"
  then "surfaces, scan and untuned must be lists, surfaces not empty"
  else .surfaces | to_entries[] | .key as $i | .value as $r | "\($r.file // "row \($i)")" as $n
    | (if ($r.file | type) != "string" or $r.file == "" then "\($n): no file" else empty end),
      (if ($r.sent_by | type) != "array" or ($r.sent_by | length) == 0 then "\($n): sent_by is empty" else empty end),
      (if ($r.targets | type) != "object" or ($r.targets | length) == 0 then "\($n): no targets"
       else $r.targets | to_entries[]
         | (if (.key | IN("haiku", "sonnet", "opus", "fable", "gpt", "gemini")) then empty else "\($n): \(.key) is not a family" end),
           (if (.value | type) != "object" or (.value.tuned_for | version | not) or (.value.checked | version | not)
            then "\($n): a malformed \(.key) version"
            elif (.value.checked | v) < (.value.tuned_for | v) then "\($n): checked \(.key) is below tuned_for"
            else empty end)
       end)
  end' "$RECORD" 2>&1)"
report "rule 1" "$out"
while IFS= read -r f; do
  if [ -n "$f" ] && [ -f "$TREE/$f" ]; then ok; else bad "rule 1: $f is gone"; fi
done <<< "$(jq -r '(.surfaces[]? | .file, (.copies // [])[]), .untuned[]?' "$RECORD" 2>/dev/null)"
[ "$fail" -eq 0 ] || finish

scanned=""
while IFS= read -r glob; do
  if [ "$#" -eq 0 ]; then
    hit="$(git -C "$TREE" ls-files -- ":(glob)$glob")"
  else
    # shellcheck disable=SC2086
    hit="$(cd "$TREE" && for f in $glob; do [ -f "$f" ] && printf '%s\n' "$f"; done)"
  fi
  if [ -z "$hit" ]; then bad "rule 2: the scan glob $glob matches no file"; continue; fi
  scanned="$scanned$hit
"
done <<< "$(jq -r '.scan[]' "$RECORD")"

out="$(jq -r --arg scanned "$scanned" '
  ([.surfaces[] | .file, (.copies // [])[]] + .untuned) as $all
  | $scanned | split("\n") | map(select(. != "")) | unique[] | . as $f
  | ([$all[] | select(. == $f)] | length) as $n
  | if $n == 0 then "\($f) is in no row, copies or untuned list" elif $n > 1 then "\($f) is listed \($n) times" else empty end
' "$RECORD" 2>&1)"
report "rule 2" "$out"

out="$(jq -r --slurpfile w "$SITES" "$JQ"'
  $w[0].sites as $s | .surfaces[] | .file as $file | .targets | to_entries[] | .key as $fam | .value.checked as $c
  | newest($s; $fam) as $n
  | if $n == null then "\($file): no site cites a \($fam) guide"
    elif ($c | v) != ($n | v) then "\($file): checked \($fam) \($c), the newest guide cited is \($n)"
    else empty end' "$RECORD" 2>&1)"
report "rule 3" "$out"

out="$(jq -r --slurpfile w "$SITES" --arg scanned "$scanned" "$JQ"'
  $w[0].sites as $s | . as $rec
  | (.surfaces[] | .file as $file | ([.file] + (.copies // [])) as $files | .targets | to_entries[] | .key as $fam | .value.tuned_for as $t
     | newest([$s[] | select(.file as $f | $files | index([$f]) != null)]; $fam) as $n
     | if $n == null then "\($file): no site in it cites a \($fam) guide"
       elif ($t | v) != ($n | v) then "\($file): tuned_for \($fam) \($t), the newest guide its sites cite is \($n)"
       else empty end),
    (($scanned | split("\n")) as $list
     | $s[] | select(.guide != null and (.file as $f | $list | index([$f]) != null)) | . as $site | ($site.guide | split(" ")[0]) as $fam
     | [$rec.surfaces[] | select((.file == $site.file or ((.copies // []) | index([$site.file]) != null)) and .targets[$fam] != null)]
     | if length == 0 then "\($site.file): site \($site.id) cites a \($fam) guide and the file has no \($fam) row" else empty end)
' "$RECORD" 2>&1)"
report "rule 4" "$out"

out="$(jq -r '.family_defaults | to_entries[] | select(.key | IN("haiku", "sonnet", "opus", "fable")) | "\(.key) \(.value)"' "$LIST" | while read -r fam id; do
  ver="$(printf '%s\n' "$id" | current_models_versions | awk -F '\t' -v fam="$fam" 'NR == 1 && $2 == fam { print $3 "." $4 }')"
  if [ -z "$ver" ]; then printf 'the default %s is %s, which names no %s version\n' "$fam" "$id" "$fam"; continue; fi
  jq -r --arg fam "$fam" --arg ver "$ver" --arg id "$id" "$JQ"'
    .surfaces[] | .file as $f | .targets[$fam] // empty | .tuned_for as $t
    | if ($ver | v) < ($t | v) then "\($f): tuned_for \($fam) \($t), the model list has \($id)" else empty end' "$RECORD"
done 2>&1)"
report "rule 5" "$out"
out="$(jq -r --slurpfile t "$RECORD" '.family_defaults as $a | [$t[0].surfaces[].targets | keys[]] | unique[]
  | select(IN("haiku", "sonnet", "opus", "fable")) | select(($a[.] // "") == "") | "the model list has no \(.) id"' "$LIST" 2>&1)"
report "rule 5" "$out"
out="$(jq -r '.surfaces[] | (.targets | keys | join(",")) as $fams | (.copies // [])[] | "\($fams) \(.)"' "$RECORD" | while read -r fams file; do
  model="$(awk '/^model:/ { print $2; exit }' "$TREE/$file")"
  [ -n "$model" ] || continue
  if [[ ",$fams," != *",$model,"* ]]; then
    printf '%s: model %s is not a family of its row\n' "$file" "$model"
  fi
done 2>&1)"
report "rule 5" "$out"

out="$(jq -r '.surfaces[].sent_by[] | select(. != "agent-tool")' "$RECORD" | sort -u | while IFS= read -r f; do
  if [ ! -f "$TREE/$f" ]; then printf '%s is not a file\n' "$f"
  elif ! grep -q -F 'prompt-target.sh' "$TREE/$f"; then printf '%s does not name prompt-target.sh\n' "$f"; fi
done 2>&1)"
report "rule 6" "$out"

if [ "$#" -eq 0 ]; then
  named="$(git -C "$TREE" grep -l -F 'prompt-targets.json')"
else
  named="$(cd "$TREE" && grep -r -l -F 'prompt-targets.json' . | sed 's|^\./||')"
fi
out=""
while IFS= read -r f; do
  case "$f" in
    ''|*.md|*.json|*.tsv|*.txt|scripts/lib/prompt-target.sh) ;;
    test-*|*/test-*) ;;
    *) out="$out${out:+
}$f reads prompt-targets.json beside the reader" ;;
  esac
done <<< "$named"
report "one reader" "$out"

[ "$#" -eq 0 ] || finish

# shellcheck source=scripts/lib/himmel-tmp.sh
. "$HERE/../lib/himmel-tmp.sh" || exit 1
tmp="$(himmel_tmp_mkdir prompt-targets-test)" || exit 1
trap 'rm -rf "$tmp"' EXIT
base="$tmp/base"
while IFS= read -r f; do
  [ -n "$f" ] || continue
  if ! mkdir -p "$base/$(dirname "$f")" || ! cp "$REAL/$f" "$base/$f"; then bad "the fixture root was not copied"; finish; fi
done <<< "$scanned$(jq -r '.surfaces[] | .file, (.copies // [])[], .sent_by[] | select(. != "agent-tool")' "$RECORD")
scripts/models/prompt-targets.json
scripts/models/wording-sites.json
scripts/models/supported-models.json
scripts/lib/prompt-target.sh"

fresh() { rm -rf "${tmp:?}/root" && cp -R "$base" "$tmp/root"; }
edit() {
  if ! jq "$2" "$tmp/root/$1" > "$tmp/edit.json" || ! mv "$tmp/edit.json" "$tmp/root/$1"; then bad "the fixture edit of $1 failed"; fi
}
rejects() {
  local got
  if got="$(bash "$0" "$tmp/root" 2>&1)"; then bad "$1: the suite passed"; return; fi
  case "$got" in *"$2"*) ok ;; *) bad "$1: [$2] not in the output: $got" ;; esac
}
accepts() {
  local got
  if got="$(bash "$0" "$tmp/root" 2>&1)"; then ok; else bad "$1: $got"; fi
}
REC=scripts/models/prompt-targets.json
WS=scripts/models/wording-sites.json
LS=scripts/models/supported-models.json

fresh
accepts "an unedited fixture root passes"

: > "$tmp/root/docs/handover/new-preface.md"
rejects "a new preface in no list fails" "rule 2: docs/handover/new-preface.md is in no row"

fresh
edit $REC '.untuned += ["docs/handover/worker-preface.md"]'
rejects "a file in two lists fails" "rule 2: docs/handover/worker-preface.md is listed 2 times"

fresh
edit $WS '.sites += [{id: "x", file: "docs/internals/lane-calibration.md", families: ["opus"], guide: "opus 6"}]'
rejects "a wording-sites copy with guide opus 6 fails until every opus row says checked 6" "rule 3: docs/handover/worker-preface.md: checked opus 5.6, the newest guide cited is 6"
edit $REC '.surfaces[0].targets.opus.checked = "6"'
rejects "one opus row checked 6 is not every opus row" "rule 3: docs/handover/afk-mode.md: checked opus 5.6"
edit $REC '(.surfaces[].targets.opus | select(. != null) | .checked) = "6"'
accepts "every opus row checked 6 passes, tuned_for unchanged"

fresh
edit $WS '.sites += [{id: "x", file: "docs/handover/afk-mode.md", families: ["fable"], guide: "fable 5.3"}]'
edit $REC '(.surfaces[].targets.fable | select(. != null) | .checked) = "5.3"'
edit $LS '.family_defaults.fable = "claude-fable-5-3"'
rejects "a fable 5.3 site in afk-mode.md fails until its tuned_for says 5.3" "rule 4: docs/handover/afk-mode.md: tuned_for fable 5.2, the newest guide its sites cite is 5.3"
edit $REC '(.surfaces[].targets.fable | select(. != null) | .tuned_for) = "5.3"'
accepts "its tuned_for at 5.3 passes"

fresh
edit $WS '.sites |= map(select(.file != "scripts/cr/floor-reviewer.md"))'
rejects "a row whose file has no guide-cited site fails" "rule 4: scripts/cr/floor-reviewer.md: no site in it cites a opus guide"

fresh
edit $WS '.sites += [{id: "x", file: "docs/handover/consult-preface.md", families: ["opus"], guide: "opus 5.5"}]'
rejects "a guide-cited site in an untuned file fails" "rule 4: docs/handover/consult-preface.md: site x cites a opus guide"

fresh
edit $WS '.sites += [{id: "x", file: ".claude/agents/edit-runner.md", families: ["haiku"], guide: "haiku 5.6"}]'
edit $REC '(.surfaces[].targets.haiku | select(. != null) | .checked) = "5.6"'
edit $LS '.family_defaults.haiku = "claude-haiku-5-6"'
rejects "a newer guide cited in a copies file fails until tuned_for says it" "rule 4: scripts/lanes/haiku-paragraphs.md: tuned_for haiku 5.5, the newest guide its sites cite is 5.6"

fresh
edit $LS 'del(.family_defaults.opus)'
rejects "an model list with no id for a row's family fails" "rule 5: the model list has no opus id"

fresh
edit $LS '.family_defaults.fable = "claude-fable-5-1"'
rejects "an model list that moves fable to 5.1 fails" "rule 5: docs/handover/afk-mode.md: tuned_for fable 5.2, the model list has claude-fable-5-1"

fresh
sed 's/^model: haiku$/model: sonnet/' "$base/.claude/agents/edit-runner.md" > "$tmp/root/.claude/agents/edit-runner.md"
rejects "a copies file on another family's alias fails" "rule 5: .claude/agents/edit-runner.md: model sonnet is not a family of its row"

fresh
cat "$base/$REC" >> "$tmp/root/$REC"
rejects "two JSON objects in the record fail" "scripts/models/prompt-targets.json is missing or malformed"

fresh
edit $REC '.surfaces[0].sent_by = []'
rejects "a row with no sent_by fails" "rule 1: docs/handover/worker-preface.md: sent_by is empty"
fresh
edit $REC '.surfaces[0].targets.opus.tuned_for = "5.x"'
rejects "a malformed version fails" "rule 1: docs/handover/worker-preface.md: a malformed opus version"
fresh
edit $REC '.surfaces[0].targets.opus.checked = "5.4"'
rejects "checked below tuned_for fails" "rule 1: docs/handover/worker-preface.md: checked opus is below tuned_for"
fresh
rm -f "$tmp/root/scripts/cr/floor-reviewer.md"
rejects "a row whose file is gone fails" "rule 1: scripts/cr/floor-reviewer.md is gone"

fresh
printf '#!/bin/sh\n' > "$tmp/root/scripts/cr/claude-floor-review.sh"
rejects "a sent_by script that does not name the reader fails" "rule 6: scripts/cr/claude-floor-review.sh does not name prompt-target.sh"
rm -f "$tmp/root/scripts/cr/claude-floor-review.sh"
rejects "a sent_by script that is gone fails" "rule 6: scripts/cr/claude-floor-review.sh is not a file"

fresh
printf '#!/bin/sh\njq . scripts/models/prompt-targets.json\n' > "$tmp/root/scripts/lib/second-reader.sh"
rejects "no tracked script but the reader and the suites names prompt-targets.json" "one reader: scripts/lib/second-reader.sh reads"

finish
