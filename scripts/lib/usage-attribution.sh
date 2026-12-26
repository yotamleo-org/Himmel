#!/usr/bin/env bash
# scripts/lib/usage-attribution.sh -- per-session token/turn attribution table
# from Claude Code transcript JSONL. Read-only.
# Usage: usage-attribution.sh <projects-root> [--since <iso>] [--top <n>]
set -euo pipefail

die() { echo "bank-attribution: $*" >&2; exit 1; }

command -v jq >/dev/null 2>&1 || die "jq is required"

PROJECTS_ROOT="${1:-}"
[ -n "$PROJECTS_ROOT" ] || die "usage: usage-attribution.sh <projects-root> [--since <iso>] [--until <iso>] [--project <slug>] [--top <n>]"
[ -d "$PROJECTS_ROOT" ] || die "not a directory: $PROJECTS_ROOT"
shift

SINCE=""
UNTIL=""
PROJECT_FILTER=""
TOP=""

while [ $# -gt 0 ]; do
  case "$1" in
    --since)
      SINCE="${2:-}"
      if ! [[ "$SINCE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,3})?Z?$ ]]; then
        die "--since must be a UTC timestamp (YYYY-MM-DDTHH:MM:SS[.fff][Z], at most 3 fractional digits, no timezone offset) -- transcript timestamps carry at most millisecond precision, and the comparison normalizes to that precision: $SINCE"
      fi
      shift 2 ;;
    --until)
      UNTIL="${2:-}"
      if ! [[ "$UNTIL" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,3})?Z?$ ]]; then
        die "--until must be a UTC timestamp (YYYY-MM-DDTHH:MM:SS[.fff][Z], at most 3 fractional digits, no timezone offset): $UNTIL"
      fi
      shift 2 ;;
    --project)
      PROJECT_FILTER="${2:-}"
      [ -n "$PROJECT_FILTER" ] || die "--project requires a project slug"
      shift 2 ;;
    --top)
      TOP="${2:-}"
      if ! [[ "$TOP" =~ ^[0-9]+$ ]]; then
        die "--top must be a non-negative integer (a negative value is a jq slice-from-the-end index, not a session count): $TOP"
      fi
      shift 2 ;;
    *) die "unknown argument: $1" ;;
  esac
done

norm_bound() {
  local t="${1%Z}" frac="000"
  case "$t" in *.*) frac="${t#*.}000"; t="${t%%.*}" ;; esac
  printf '%s.%s' "$t" "${frac:0:3}"
}
if [ -n "$SINCE" ] && [ -n "$UNTIL" ] && ! [[ "$(norm_bound "$SINCE")" < "$(norm_bound "$UNTIL")" ]]; then
  die "--until must be later than --since: $UNTIL <= $SINCE"
fi

# shellcheck source=prim.sh
. "$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prim.sh" || die "cannot load scripts/lib/prim.sh"
WORKDIR="$(tmpdir)" || exit 1
trap 'rm -rf "$WORKDIR"' EXIT

SUMMARIES="$WORKDIR/summaries.ndjson"
: > "$SUMMARIES"

# shellcheck disable=SC2016  # jq's own $vars, expanded by jq via --arg, not bash
PASS1_MAIN_PROGRAM='
def content_text($row):
  ($row.message.content) as $c
  | if ($c|type) == "string" then $c
    elif ($c|type) == "array" and (($c[0]|type) == "object") then (($c[0].text // $c[0].content // ""))
    else "" end;

def is_tool_result($row):
  ($row.toolUseResult != null)
  or (($row.message.content|type) == "array"
      and (($row.message.content[0]|type) == "object")
      and (($row.message.content[0].type // "") == "tool_result"));

def classify($s):
  if ($s | startswith("Another Claude session sent a message:")) or ($s | startswith("<cross-session-message")) then "cs"
  elif ($s | startswith("<task-notification>")) or ($s | startswith("[SYSTEM NOTIFICATION")) or ($s | startswith("[Cross-session idle notice]")) then "mon"
  else null end;

def is_command_body($s):
  ($s | startswith("<command-name>")) or ($s | startswith("<command-message>"));

def has_skill_tool_use($row):
  ($row.message.content // []) as $c
  | ($c | type) == "array"
  and ($c | any(.type == "tool_use" and .name == "Skill"));

def is_queued_command($row):
  ($row.attachment.type // "") == "queued_command";

def norm_ts(s):
  if s == null or s == "" then null
  else
    (s | rtrimstr("Z") | split(".")) as $parts
    | ($parts[0] + "." + ((($parts[1] // "0") + "000000") | .[0:3]))
  end;

def in_window($row):
  if $row.timestamp == null then ($until == "")
  else (($since == "") or (norm_ts($row.timestamp) >= norm_ts($since)))
       and (($until == "") or (norm_ts($row.timestamp) < norm_ts($until)))
  end;

def main_init:
  {wake: "op", afterSkill: false, pendingEvent: false, seen: {}, name: null, aititle: null, named: false, account: null,
   main: {turns: 0, op: 0, cs: 0, mon: 0, input: 0, cache_read: 0, cache_create: 0, output: 0},
   firstResp: {op: 0, cs: 0, mon: 0},
   sub:  {turns: 0, input: 0, cache_read: 0, cache_create: 0, output: 0}};

def main_step($row):
  if $row.type == "custom-title" then (.name = $row.customTitle | .named = true)
  elif $row.type == "ai-title" then (if .name == null then .aititle = $row.aiTitle else . end)
  elif $row.type == "bridge-session" then .account = $row.ownerAccountUuid
  elif $row.type == "attachment" and is_queued_command($row) then
    (.wake = "mon" | .afterSkill = false | .pendingEvent = true)
  elif $row.type == "user" and ($row.isSidechain != true) and (is_tool_result($row) | not) then
    (content_text($row)) as $txt
    | (classify($txt)) as $c
    | if $c != null then
        (.wake = $c | .afterSkill = false | .pendingEvent = true)
      elif ($row.isMeta == true) and (.afterSkill or is_command_body($txt)) then
        (if is_command_body($txt) then .afterSkill = false else . end)
      else
        (.wake = "op" | .afterSkill = false | .pendingEvent = true)
      end
  elif $row.type == "assistant" then
    (if has_skill_tool_use($row) then .afterSkill = true else . end)
    | if $row.forkedFrom != null then .pendingEvent = false
      elif (in_window($row)) and ($row.requestId != null)
         and ((.seen[$row.requestId] // false) | not) then
        (.seen[$row.requestId] = true)
        | ($row.message.usage // {}) as $u
        | if $row.isSidechain == true then
            .sub.turns += 1
            | .sub.input += ($u.input_tokens // 0)
            | .sub.cache_read += ($u.cache_read_input_tokens // 0)
            | .sub.cache_create += ($u.cache_creation_input_tokens // 0)
            | .sub.output += ($u.output_tokens // 0)
          else
            .main.turns += 1
            | .main[.wake] += 1
            | .main.input += ($u.input_tokens // 0)
            | .main.cache_read += ($u.cache_read_input_tokens // 0)
            | .main.cache_create += ($u.cache_creation_input_tokens // 0)
            | .main.output += ($u.output_tokens // 0)
            | if .pendingEvent then
                .firstResp[.wake] += ($u.input_tokens // 0)
                | .pendingEvent = false
              else . end
          end
      else . end
  else . end;

def main_out($sid; $slug):
  {sessionId: $sid, slug: $slug,
   name: (.name // .aititle // null), named: .named,
   account: (if .account then .account[0:8] else null end),
   turns: .main.turns, op: .main.op, cs: .main.cs, mon: .main.mon,
   input: .main.input, cache_read: .main.cache_read,
   cache_create: .main.cache_create, output: .main.output,
   first_resp_op: .firstResp.op, first_resp_cs: .firstResp.cs, first_resp_mon: .firstResp.mon,
   sub_turns: .sub.turns, sub_input: .sub.input, sub_cache_read: .sub.cache_read,
   sub_cache_create: .sub.cache_create, sub_output: .sub.output};
'

# shellcheck disable=SC2016  # jq's own $vars, expanded by jq via --arg, not bash
PASS1_SUB_PROGRAM='
def norm_ts(s):
  if s == null or s == "" then null
  else
    (s | rtrimstr("Z") | split(".")) as $parts
    | ($parts[0] + "." + ((($parts[1] // "0") + "000000") | .[0:3]))
  end;

def in_window($row):
  if $row.timestamp == null then ($until == "")
  else (($since == "") or (norm_ts($row.timestamp) >= norm_ts($since)))
       and (($until == "") or (norm_ts($row.timestamp) < norm_ts($until)))
  end;

def sub_init:
  {seen: {}, sub: {turns: 0, input: 0, cache_read: 0, cache_create: 0, output: 0}};

def sub_step($row):
  if $row.type == "assistant" and $row.forkedFrom == null and (in_window($row)) and ($row.requestId != null)
     and ((.seen[$row.requestId] // false) | not) then
    (.seen[$row.requestId] = true)
    | ($row.message.usage // {}) as $u
    | .sub.turns += 1
    | .sub.input += ($u.input_tokens // 0)
    | .sub.cache_read += ($u.cache_read_input_tokens // 0)
    | .sub.cache_create += ($u.cache_creation_input_tokens // 0)
    | .sub.output += ($u.output_tokens // 0)
  else . end;

def sub_out($sid; $slug):
  {sessionId: $sid, slug: $slug, name: null, named: false, account: null,
   turns: 0, op: 0, cs: 0, mon: 0, input: 0, cache_read: 0, cache_create: 0, output: 0,
   first_resp_op: 0, first_resp_cs: 0, first_resp_mon: 0,
   sub_turns: .sub.turns, sub_input: .sub.input, sub_cache_read: .sub.cache_read,
   sub_cache_create: .sub.cache_create, sub_output: .sub.output};
'

# shellcheck disable=SC2016  # jq's own $vars
PASS1_BATCH_PROGRAM='
def parts($f): $f | ltrimstr($root + "/") | split("/");
def is_sub($f): (parts($f) | length) == 4;
reduce (inputs as $row | [input_filename, $row]) as [$f, $row] ({__f: null, __done: []};
  if .__f != $f then
    . as $prev
    | (if is_sub($f) then sub_init else main_init end)
    + {__f: $f, __sub: is_sub($f), __done: ($prev.__done + (if $prev.__f == null then [] else [$prev | del(.__done)] end))}
  else . end
  | if .__sub then sub_step($row) else main_step($row) end)
| (.__done + (if .__f == null then [] else [del(.__done)] end))[]
| .__f as $f | parts($f) as $p
| if .__sub then sub_out($p[1]; $p[0]) else main_out($p[1] | rtrimstr(".jsonl"); $p[0]) end
'

SKIPPED=0
summarize_one() {
  local f="$1" p slug sid program what="transcript"
  program="$PASS1_MAIN_PROGRAM reduce inputs as \$row (main_init; main_step(\$row)) | main_out(\$sid; \$slug)"
  p="${f#"$PROJECTS_ROOT"/}"; slug="${p%%/*}"; p="${p#*/}"
  case "$p" in
    */subagents/*)
      sid="${p%%/*}"; what="subagent transcript"
      program="$PASS1_SUB_PROGRAM reduce inputs as \$row (sub_init; sub_step(\$row)) | sub_out(\$sid; \$slug)" ;;
    *) sid="${p%.jsonl}" ;;
  esac
  if ! jq -nc --arg sid "$sid" --arg slug "$slug" --arg since "$SINCE" --arg until "$UNTIL" "$program" "$f" >> "$SUMMARIES"; then
    echo "bank-attribution: skipped unreadable $what (its whole contribution is dropped, not just the bad row): $f" >&2
    SKIPPED=$((SKIPPED + 1))
  fi
}

BATCH=()
summarize_batch() {
  local out f
  [ "${#BATCH[@]}" -gt 0 ] || return 0
  if out="$(jq -nc --arg root "$PROJECTS_ROOT" --arg since "$SINCE" --arg until "$UNTIL" \
       "$PASS1_MAIN_PROGRAM $PASS1_SUB_PROGRAM $PASS1_BATCH_PROGRAM" "${BATCH[@]}" 2>/dev/null)"; then
    [ -z "$out" ] || printf '%s\n' "$out" >> "$SUMMARIES"
  else
    for f in "${BATCH[@]}"; do summarize_one "$f"; done
  fi
  BATCH=()
}
queue() {
  [ -e "$1" ] || return 0
  if [ ! -s "$1" ]; then summarize_batch; summarize_one "$1"; return 0; fi
  BATCH+=("$1")
  [ "${#BATCH[@]}" -lt 200 ] || summarize_batch
}

for slug_dir in "$PROJECTS_ROOT"/*/; do
  [ -d "$slug_dir" ] || continue
  if [ -n "$PROJECT_FILTER" ]; then
    slug="${slug_dir%/}"
    [ "${slug##*/}" = "$PROJECT_FILTER" ] || continue
  fi
  for f in "$slug_dir"*.jsonl; do queue "$f"; done
  for sub_dir in "$slug_dir"*/subagents; do
    [ -d "$sub_dir" ] || continue
    for sf in "$sub_dir"/*.jsonl; do queue "$sf"; done
  done
done
summarize_batch

# shellcheck disable=SC2016  # jq's own $vars, expanded by jq via --arg, not bash
PASS2_PROGRAM='
def md_safe(s): (s | gsub("\\|"; "\\|") | gsub("\r\n|\n|\r"; " "));

def tot(r): (r.input + r.cache_read + r.cache_create + r.output
             + r.sub_input + r.sub_cache_read + r.sub_cache_create + r.sub_output);

def merge(a; b):
  { sessionId: a.sessionId, slug: a.slug,
    name: (a.name // b.name), named: (a.named or b.named),
    account: (a.account // b.account),
    turns: (a.turns + b.turns), op: (a.op + b.op), cs: (a.cs + b.cs), mon: (a.mon + b.mon),
    input: (a.input + b.input), cache_read: (a.cache_read + b.cache_read),
    cache_create: (a.cache_create + b.cache_create), output: (a.output + b.output),
    first_resp_op: (a.first_resp_op + b.first_resp_op),
    first_resp_cs: (a.first_resp_cs + b.first_resp_cs),
    first_resp_mon: (a.first_resp_mon + b.first_resp_mon),
    sub_turns: (a.sub_turns + b.sub_turns), sub_input: (a.sub_input + b.sub_input),
    sub_cache_read: (a.sub_cache_read + b.sub_cache_read),
    sub_cache_create: (a.sub_cache_create + b.sub_cache_create),
    sub_output: (a.sub_output + b.sub_output) };

. as $rows
| (group_by(.sessionId) | map(reduce .[] as $r (.[0] | .turns=0|.op=0|.cs=0|.mon=0|.input=0|.cache_read=0|.cache_create=0|.output=0|.first_resp_op=0|.first_resp_cs=0|.first_resp_mon=0|.sub_turns=0|.sub_input=0|.sub_cache_read=0|.sub_cache_create=0|.sub_output=0|.name=null|.named=false|.account=null; merge(.; $r)))) as $sessions
| ($sessions | map(select(.turns > 0 or .sub_turns > 0)
    | .name = (.name // (.sessionId[0:8])))) as $active
| ($active | sort_by(-(.input + .cache_read))) as $sorted
| (if $top == "" then $sorted else $sorted[0:($top|tonumber)] end) as $shown
| ($active | map(tot(.)) | add // 0) as $grand
| ($active | map(select(.named) | tot(.)) | add // 0) as $attributed
| ($active | map(.input) | add // 0) as $tin
| ($active | map(.cache_read) | add // 0) as $tcr
| ($active | map(.cache_create) | add // 0) as $tcc
| ($active | map(.output) | add // 0) as $tout
| ($active | map(.turns) | add // 0) as $tturns
| ($active | map(.sub_turns) | add // 0) as $tsub
| ($active | map(.sub_input) | add // 0) as $tsin
| ($active | map(.sub_cache_read) | add // 0) as $tscr
| ($active | map(.sub_cache_create) | add // 0) as $tscc
| ($active | map(.sub_output) | add // 0) as $tsout
| ($active | map(.first_resp_op) | add // 0) as $tfr_op
| ($active | map(.first_resp_cs) | add // 0) as $tfr_cs
| ($active | map(.first_resp_mon) | add // 0) as $tfr_mon
| (
    "| session | slug | account | turns | input | cache_read | cache_create | output | wake (op/cs/mon) | subagent turns | first-resp-input (op/cs/mon) |",
    "|---|---|---|---|---|---|---|---|---|---|---|",
    ($shown[] | (
        (if .turns > 0 then
          "| \(md_safe(.name)) | \(md_safe(.slug)) | \(.account // "n/a") | \(.turns) | \(.input) | \(.cache_read) | \(.cache_create) | \(.output) | \(.op)/\(.cs)/\(.mon) | \(.sub_turns) | \(.first_resp_op)/\(.first_resp_cs)/\(.first_resp_mon) |"
        else empty end),
        (if .sub_turns > 0 then
          "| \(md_safe(.name)) (subagents) | \(md_safe(.slug)) | \(.account // "n/a") | \(.sub_turns) | \(.sub_input) | \(.sub_cache_read) | \(.sub_cache_create) | \(.sub_output) | - | - | - |"
        else empty end)
      )),
    "| **total** | | | \($tturns) | \($tin) | \($tcr) | \($tcc) | \($tout) | | \($tsub) | \($tfr_op)/\($tfr_cs)/\($tfr_mon) |",
    "| **total (subagents)** | | | \($tsub) | \($tsin) | \($tscr) | \($tscc) | \($tsout) | | | - |",
    "",
    "attributed \(if $grand == 0 then 0 else (($attributed * 10000 / $grand) | round / 100) end) % of tokens to named sessions (main + subagent tokens combined)"
  )
'

jq -s --arg top "$TOP" -r "$PASS2_PROGRAM" "$SUMMARIES"

if [ "$SKIPPED" -gt 0 ]; then
  echo "attributed totals are INCOMPLETE: $SKIPPED unreadable transcript(s) skipped (see stderr above for paths)" >&2
  exit 2
fi
