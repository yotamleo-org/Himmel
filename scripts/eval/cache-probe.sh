#!/usr/bin/env bash
# scripts/eval/cache-probe.sh - measure prompt-cache behaviour from session transcripts, read-only.

set -u

usage() {
  cat >&2 <<'USAGE'
scripts/eval/cache-probe.sh - measure prompt-cache behaviour from session
transcripts. READ-ONLY: it only reads the JSONL files you give
it, prints a deterministic report, and exits with a verdict code. It is the
check behind docs/internals/prompt-cache.md - a cache claim is not TRUE until
one of these modes (or a fixture scenario in test-cache-probe.sh) shows it.

Usage:
  cache-probe.sh invalidation --event <epoch|YYYY-MM-DDTHH:MM:SSZ|@file> \
                 [--turns N] [--min-turns N] <session.jsonl>...
      Did the event invalidate the prompt cache of the sessions live across
      it? Per session: cache_read vs cache_creation for the N turns before
      and after; only the FIRST transition after the event is judged (a
      prefix change shows on the next turn, so a later rewrite is unrelated).
      A transition is a full-prefix REWRITE when cache_read
      collapses (< half the previous turn's) while cache_creation carries the
      load; a rewrite is then explained away as `compacted` (a
      compact_boundary row between the turns, or the context shrank > 25%)
      or `ttl` (the gap to the previous turn reached the session's cache TTL),
      and only an unexplained one is `invalidated`.
        exit 0 not-invalidated (>= 1 kept session, no invalidated one)
        exit 1 invalidated     (any session invalidated)
        exit 2 inconclusive    (no session both sides of the event, or every
                                live one was explained by compaction/ttl)
  cache-probe.sh idle-gap <session.jsonl>...
      Does an idle gap past the TTL re-pay the prefix, and a shorter one not?
      The TTL is per session: 3600s when the last cache write used the 1h
      tier (usage.cache_creation.ephemeral_1h_input_tokens), else 300s.
        exit 0 ttl-consistent | 1 ttl-inconsistent | 2 inconclusive
      Each counted warm_rewrote also prints a `rewrite-cause` line: entrypoint,
      restart=yes when a SessionStart:resume sits between the two turns, what
      the new request changed against the previous one (tools-removed/added/
      changed, system-changed, message-changed:<first index>,
      history-truncated:<new length>, from the transcript's api-request rows;
      no-request-rows when either turn has no request row of its own), and
      the thinking_drop as <reason>:<blocks>@<first message index>.
  cache-probe.sh first-turn <session.jsonl>...
      Does a session's first request read a warm shared prefix
      (cache_read_input_tokens > 0), or start cold?
        exit 0 warm-start (>= half the sessions) | 1 cold-start | 2 no sessions
  cache-probe.sh summary [--since <epoch|YYYY-MM-DDTHH:MM:SSZ|@file>]
                 [--until <epoch|YYYY-MM-DDTHH:MM:SSZ|@file>] <session.jsonl>...
      Per-session and fleet JSON summary over a window: cache read ratio,
      cold rewrites split into ttl, compacted and invalidated, and the tokens
      those rewrites wrote.
        exit 0 ok
  exit 64 = usage error (bad mode/flag/event, unreadable file).

Every mode ends with `verdict: <word> <counts>` and a `read-ratio:` line
(cache_read / (input + cache_read + cache_creation) over the turns used).
Rows are deduplicated by message.id (a message streams as several rows that
repeat one usage object) and sorted by timestamp. A forked session's file also
holds its parent's rows, each marked forkedFrom: they only say what came before
the fork's own first request and are never counted, so a request that
forks copied counts once. Needs bash 3.2+ and jq.

USAGE
  exit 64
}
die() { echo "cache-probe: $*" >&2; exit 64; }

command -v jq >/dev/null 2>&1 || die "jq is required"

[ $# -ge 1 ] || usage
MODE="$1"; shift
case "$MODE" in invalidation|idle-gap|first-turn|summary) ;; -h|--help) usage ;; *) die "unknown mode '$MODE' (invalidation|idle-gap|first-turn|summary)" ;; esac

EVENT_RAW=""; SINCE_RAW=""; UNTIL_RAW=""; HAS_SINCE=0; HAS_UNTIL=0; TURNS=3; MIN_TURNS=2; FILES=""
while [ $# -gt 0 ]; do
  case "$1" in
    --event) [ $# -ge 2 ] || die "--event needs a value"; EVENT_RAW="$2"; shift 2 ;;
    --since) [ $# -ge 2 ] || die "--since needs a value"; [ -n "$2" ] || die "unparseable --since ''"; SINCE_RAW="$2"; HAS_SINCE=1; shift 2 ;;
    --until) [ $# -ge 2 ] || die "--until needs a value"; [ -n "$2" ] || die "unparseable --until ''"; UNTIL_RAW="$2"; HAS_UNTIL=1; shift 2 ;;
    --turns) [ $# -ge 2 ] || die "--turns needs a value"; TURNS="$2"; shift 2 ;;
    --min-turns) [ $# -ge 2 ] || die "--min-turns needs a value"; MIN_TURNS="$2"; shift 2 ;;
    -h|--help) usage ;;
    --*) die "unknown flag '$1'" ;;
    *) [ -r "$1" ] || die "cannot read '$1'"; FILES="$FILES
$1"; shift ;;
  esac
done
[ -n "$FILES" ] || die "no session files given"
case "$TURNS$MIN_TURNS" in *[!0-9]*) die "--turns/--min-turns must be integers" ;; esac
if [ "${TURNS:-0}" -lt 1 ] || [ "${MIN_TURNS:-0}" -lt 1 ]; then die "--turns/--min-turns must be >= 1"; fi

parse_ts() {
  local raw="$1" flag="$2" val
  [ -n "$raw" ] || die "unparseable $flag '$raw'"
  case "$raw" in
    @*) local f="${raw#@}"; [ -e "$f" ] || die "$flag file '$f' not found"
        val=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null) || die "cannot stat '$f'" ;;
    *[!0-9]*) val=$(jq -nr --arg e "$raw" '$e | fromdateiso8601' 2>/dev/null) || die "unparseable $flag '$raw' (use epoch seconds or YYYY-MM-DDTHH:MM:SSZ)" ;;
    *) val="$raw" ;;
  esac
  [ -n "$val" ] || die "unparseable $flag '$raw'"
  printf '%s\n' "$val"
}

EVENT=0; SINCE="null"; UNTIL="null"
if [ "$MODE" = invalidation ]; then
  [ -n "$EVENT_RAW" ] || die "invalidation needs --event <epoch|ISO-Z|@file>"
  EVENT=$(parse_ts "$EVENT_RAW" "--event") || exit 64
fi
if [ "$HAS_SINCE" -eq 1 ] || [ "$HAS_UNTIL" -eq 1 ]; then
  [ "$MODE" = summary ] || die "--since/--until are only valid in summary mode"
  [ "$HAS_SINCE" -eq 1 ] && { SINCE=$(parse_ts "$SINCE_RAW" "--since") || exit 64; }
  [ "$HAS_UNTIL" -eq 1 ] && { UNTIL=$(parse_ts "$UNTIL_RAW" "--until") || exit 64; }
  if [ "$SINCE" != null ] && [ "$UNTIL" != null ] && [ "$SINCE" -gt "$UNTIL" ]; then
    die "--since must be <= --until"
  fi
fi

read -r -d '' JQ_PROG <<'JQ'
def secs: (.timestamp // "" | sub("\\.[0-9]+Z$"; "Z")) as $s
          | try ($s | fromdateiso8601) catch null;
def ctx: .in + .cr + .cc;
def rewrite($p; $c): $p.cr > 0 and ($c.cr < 0.5 * $p.cr) and ($c.cc > $c.cr);
def cls($p; $c; $comp; $ttl):
  if (rewrite($p; $c) | not) then "kept"
  elif $comp or (($c | ctx) < 0.75 * ($p | ctx)) then "compacted"
  elif ($c.t - $p.t) >= $ttl then "ttl"
  else "invalidated" end;
def mean(k): if length == 0 then 0 else ((map(.[k]) | add) / length | floor) end;
def history($byid):
  if .base == null then .tail
  else . as $r | $byid[.base] as $b
    | if $b == null then null
      else ($b | history($byid)) as $m
        | if $m == null then null else $m[:$r.keep] + $r.tail end
      end
  end;
def changes($a; $b; $shapes; $byid):
  if $a == null or $b == null or $a.id == $b.id then ["no-request-rows"]
  else
    ( if $a.shapeHash == $b.shapeHash then []
      else $shapes[$a.shapeHash // ""] as $x | $shapes[$b.shapeHash // ""] as $y
        | if $x == null or $y == null then ["shape-changed"]
          else (INDEX($x.tools[]?; .name)) as $xt | (INDEX($y.tools[]?; .name)) as $yt
            | [ ["tools-removed", (($xt | keys) - ($yt | keys))],
                ["tools-added", (($yt | keys) - ($xt | keys))],
                ["tools-changed", [ $xt | keys[] | select($yt[.] != null and $yt[.] != $xt[.]) ]]
                | select(.[1] | length > 0) | .[0] + ":" + (.[1] | join(",")) ]
              + (if $x.system != $y.system then ["system-changed"] else [] end)
              | if length == 0 then ["shape-changed"] else . end
          end
      end )
    + ( ($a | history($byid)) as $m | ($b | history($byid)) as $n
        | if $m == null or $n == null then ["history-unreadable"]
          else ([ first(range(0; [($m | length), ($n | length)] | min) | select($m[.] != $n[.])) ]
                | map("message-changed:\(.)"))
               + (if ($n | length) < ($m | length) then ["history-truncated:\($n | length)"] else [] end)
          end )
    | if length == 0 then ["no-shape-or-message-change"] else . end
  end;

. as $raw
| [ .[] | select(.type == "assistant" and .message.usage != null and .message.id != null)
  | select(.message.model != "<synthetic>" and any(.message.usage | .input_tokens, .cache_read_input_tokens, .cache_creation_input_tokens, .cache_creation; . != null))
  | { id: .message.id, t: secs, own: (.forkedFrom | not),
      in: (.message.usage.input_tokens // 0),
      cr: (.message.usage.cache_read_input_tokens // 0),
      cc: (.message.usage.cache_creation_input_tokens // 0),
      h1: (.message.usage.cache_creation.ephemeral_1h_input_tokens // 0) }
  | select(.t != null) ] as $rows
| ($rows | group_by(.id) | map(.[0]) | sort_by(.t, .id)) as $T
| ([ .[] | select(.type == "system" and .subtype == "compact_boundary") | secs | select(. != null) ]) as $C
| (($T | map(select(.cc > 0)) | last) as $w | if $w != null and $w.h1 > 0 then 3600 else 300 end) as $ttl
| ($T | map(select(.own))) as $O
| ($O | map(.cr) | add // 0) as $sumcr
| ($O | map(.in + .cr + .cc) | add // 0) as $sumall
| def comp($p; $c): any($C[]; . > $p.t and . <= $c.t);
  if $mode == "first-turn" then
    ($O | first // null) as $f
    | if $f == null then empty
      else [ $sid, (if $f.cr > 0 then "warm" else "cold" end), $f.in, $f.cr, $f.cc, $sumcr, $sumall ] | @tsv end
  elif $mode == "idle-gap" then
    ([ range(1; $T | length) as $i | { p: $T[$i - 1], c: $T[$i] } | select(.c.own) ]
      | map(. + { gap: (.c.t - .p.t), comp: (comp(.p; .c) or ((.c | ctx) < 0.75 * (.p | ctx))) } | select(.comp | not))) as $P
    | ($P | map(select(.gap >= $ttl))) as $cold
    | ($P | map(select(.gap >= 60 and .gap < $ttl))) as $warm
    | ($warm | map(select(rewrite(.p; .c)))) as $bad
    | ([ $sid, $ttl, ($cold | length), ($cold | map(select(rewrite(.p; .c))) | length),
         ($warm | length), ($bad | length), $sumcr, $sumall ] | @tsv),
      ( select($bad | length > 0)
        | ([ $raw | to_entries[] | select(.value.type == "api-request" and .value.querySource == "sdk") ]) as $R
        | (INDEX($R[].value; .id)) as $byid
        | (INDEX($raw[] | select(.type == "api-request-shape"); .shapeHash) | map_values(.shape)) as $shapes
        | (reduce ($raw | to_entries[] | select(.value.type == "assistant" and .value.message.id != null)) as $e
             ({}; .[$e.value.message.id] //= $e.key)) as $at
        | def request($i): [ $R[] | select(.key < $i) | .value ] | last;
          $bad[]
        | $at[.p.id] as $i | $at[.c.id] as $j
        | $raw[$i:$j] as $between
        | ([ $between[] | select(.type == "attachment" and .attachment.type == "thinking_drop")
             | .attachment.newlyDropped | select(. != null)
             | "\(.reason):\(.blockCount)@\(.first.messageIndex)" ] | first // "none") as $drop
        | [ "/rewrite-cause", $sid,(.c.t | todateiso8601), "gap_s=\(.gap)",
            "entrypoint=\($raw[$j].entrypoint // "unknown")",
            "restart=" + (if any($between[]; .type == "attachment" and .attachment.hookName == "SessionStart:resume") then "yes" else "no" end),
            "cause=" + (changes(request($i); request($j); $shapes; $byid) | join(";")),
            "drop=\($drop)" ]
        | @tsv )
  elif $mode == "summary" then
    ($O | map(select(($since == null or .t >= $since) and ($until == null or .t <= $until)))) as $W
    | if ($W | length) == 0 then empty
      else
        (reduce $T[] as $x ({ ttl: 300, last_ttl: 300, prev: null, rw: [] };
          (if .prev != null and $x.own and ($since == null or $x.t >= $since) and ($until == null or $x.t <= $until)
           then cls(.prev; $x; comp(.prev; $x); .ttl) else "kept" end) as $k
          | (if $x.cc > 0 then (if $x.h1 > 0 then 3600 else 300 end) else .ttl end) as $nttl
          | {
              ttl: $nttl,
              last_ttl: (if ($until == null or $x.t <= $until) then $nttl else .last_ttl end),
              prev: $x,
              rw: (.rw + (if $k != "kept" then [{ k: $k, cc: $x.cc }] else [] end))
            }
        )) as $st
        | ($W | map(.cr) | add // 0) as $wcr
        | ($W | map(.in + .cr + .cc) | add // 0) as $wall
        | $st.rw as $rw
        | ($rw | map(select(.k == "ttl"))) as $rt
        | ($rw | map(select(.k == "compacted"))) as $rc
        | ($rw | map(select(.k == "invalidated"))) as $ri
        | {
            session: $sid,
            turns: ($W | length),
            ttl_s: $st.last_ttl,
            cache_read: $wcr,
            total_tokens: $wall,
            read_ratio: (if $wall > 0 then ($wcr / $wall) else null end),
            rewrites: {
              ttl: ($rt | length),
              compacted: ($rc | length),
              invalidated: ($ri | length),
              total: ($rw | length)
            },
            rewrite_tokens: {
              ttl: ($rt | map(.cc) | add // 0),
              compacted: ($rc | map(.cc) | add // 0),
              invalidated: ($ri | map(.cc) | add // 0),
              total: ($rw | map(.cc) | add // 0)
            }
          }
      end
  else
    ($T | map(select(.t < $event)) | .[-$n:]) as $B
    | ($T | map(select(.t >= $event)) | .[:$n]) as $A
    | if ($B | length) == 0 or ($A | length) == 0 or ($A[0].own | not) then empty
      else
        ([ ($B | last) ] + $A) as $seq
        | ([ cls($seq[0]; $seq[1]; comp($seq[0]; $seq[1]); $ttl) ]) as $K
        | (if ($B | length) < $min or ($A | length) < $min then "inconclusive"
           elif ($K | index("invalidated")) != null then "invalidated"
           elif ($K | index("compacted")) != null then "compacted"
           elif ($K | index("ttl")) != null then "ttl"
           else "kept" end) as $class
        | [ $sid, $class, ($B | length), ($A | length),
            ($B | mean("cr")), ($B | mean("cc")), ($A | mean("cr")), ($A | mean("cc")),
            (($A | first).t - ($B | last).t), (($B + $A) | map(select(.own) | .cr) | add // 0),
            (($B + $A) | map(select(.own) | .in + .cr + .cc) | add // 0) ] | @tsv
      end
  end
JQ

ROWS=""; SKIPPED=0
OLDIFS=$IFS; IFS='
'
for f in $(printf '%s\n' "$FILES" | sed '/^$/d' | LC_ALL=C sort); do
  sid=$(basename "$f" .jsonl)
  if [ "$MODE" = summary ]; then
    if row=$(jq -crs --arg mode "$MODE" --arg sid "$sid" --argjson event "$EVENT" \
          --argjson since "$SINCE" --argjson until "$UNTIL" \
          --argjson n "$TURNS" --argjson min "$MIN_TURNS" "$JQ_PROG" "$f"); then
      [ -n "$row" ] && ROWS="$ROWS$row
"
    else
      SKIPPED=$((SKIPPED + 1))
    fi
  else
    row=$(jq -rs --arg mode "$MODE" --arg sid "$sid" --argjson event "$EVENT" \
          --argjson since "$SINCE" --argjson until "$UNTIL" \
          --argjson n "$TURNS" --argjson min "$MIN_TURNS" "$JQ_PROG" "$f") || { IFS=$OLDIFS; die "cannot parse '$f' as JSONL"; }
    [ -n "$row" ] && ROWS="$ROWS$row
"
  fi
done
IFS=$OLDIFS

case "$MODE" in
  invalidation)
    echo "cache-probe invalidation event=$EVENT turns=$TURNS min-turns=$MIN_TURNS"
    printf 'session\tclass\tturns_before\tturns_after\tcr_before\tcc_before\tcr_after\tcc_after\tgap_s\n'
    printf '%s' "$ROWS" | awk -F'\t' 'NF { print $1 "\t" $2 "\t" $3 "\t" $4 "\t" $5 "\t" $6 "\t" $7 "\t" $8 "\t" $9 }'
    printf '%s' "$ROWS" | awk -F'\t' '
      NF { n[$2]++; cr += $10; all += $11 }
      END {
        k = n["kept"] + 0; v = n["invalidated"] + 0; c = n["compacted"] + 0; t = n["ttl"] + 0; i = n["inconclusive"] + 0
        word = (v > 0) ? "invalidated" : (k > 0 ? "not-invalidated" : "inconclusive")
        printf "read-ratio: %.1f%% over %.0f tokens\n", (all > 0 ? 100 * cr / all : 0), all
        printf "verdict: %s kept=%d invalidated=%d compacted=%d ttl=%d inconclusive=%d\n", word, k, v, c, t, i
        exit (word == "invalidated") ? 1 : (word == "inconclusive" ? 2 : 0)
      }'
    exit $? ;;
  idle-gap)
    echo "cache-probe idle-gap (cold expected at gap >= session TTL, warm expected at 60s <= gap < TTL)"
    printf 'session\tttl_s\tcold_expected\tcold_rewrote\twarm_expected\twarm_rewrote\n'
    printf '%s' "$ROWS" | awk -F'\t' 'NF && $1 != "/rewrite-cause" { print $1 "\t" $2 "\t" $3 "\t" $4 "\t" $5 "\t" $6 }'
    printf '%s' "$ROWS" | awk -F'\t' '$1 == "/rewrite-cause" { print substr($0, 2) }'
    printf '%s' "$ROWS" | awk -F'\t' '
      NF && $1 != "/rewrite-cause" { ce += $3; cw += $4; we += $5; ww += $6; cr += $7; all += $8 }
      END {
        if (ce == 0) word = "inconclusive"
        else if (cw >= 0.8 * ce && (we == 0 || ww <= 0.2 * we)) word = "ttl-consistent"
        else word = "ttl-inconsistent"
        printf "read-ratio: %.1f%% over %.0f tokens\n", (all > 0 ? 100 * cr / all : 0), all
        printf "verdict: %s cold-expected=%d cold-rewrote=%d warm-expected=%d warm-rewrote=%d\n", word, ce, cw, we, ww
        exit (word == "ttl-consistent") ? 0 : (word == "ttl-inconsistent" ? 1 : 2)
      }'
    exit $? ;;
  first-turn)
    echo "cache-probe first-turn"
    printf 'session\tstart\tinput\tcache_read\tcache_create\n'
    printf '%s' "$ROWS" | awk -F'\t' 'NF { print $1 "\t" $2 "\t" $3 "\t" $4 "\t" $5 }'
    printf '%s' "$ROWS" | awk -F'\t' '
      NF { n++; if ($2 == "warm") w++; cr += $6; all += $7 }
      END {
        word = (n == 0) ? "inconclusive" : (2 * w >= n ? "warm-start" : "cold-start")
        printf "read-ratio: %.1f%% over %.0f tokens\n", (all > 0 ? 100 * cr / all : 0), all
        printf "verdict: %s warm=%d cold=%d\n", word, w + 0, n - w
        exit (word == "warm-start") ? 0 : (word == "cold-start" ? 1 : 2)
      }'
    exit $? ;;
  summary)
    printf '%s' "$ROWS" | jq -s --argjson since "$SINCE" --argjson until "$UNTIL" --argjson skipped "$SKIPPED" '
      {
        schema: 1,
        window: { since: $since, until: $until },
        skipped_files: $skipped,
        fleet: (
          (map(.cache_read) | add // 0) as $cr
          | (map(.total_tokens) | add // 0) as $all
          | {
              sessions: length,
              turns: (map(.turns) | add // 0),
              cache_read: $cr,
              total_tokens: $all,
              read_ratio: (if $all > 0 then ($cr / $all) else null end),
              rewrites: {
                ttl: (map(.rewrites.ttl) | add // 0),
                compacted: (map(.rewrites.compacted) | add // 0),
                invalidated: (map(.rewrites.invalidated) | add // 0),
                total: (map(.rewrites.total) | add // 0)
              },
              rewrite_tokens: {
                ttl: (map(.rewrite_tokens.ttl) | add // 0),
                compacted: (map(.rewrite_tokens.compacted) | add // 0),
                invalidated: (map(.rewrite_tokens.invalidated) | add // 0),
                total: (map(.rewrite_tokens.total) | add // 0)
              }
            }
        ),
        sessions: .
      }'
    exit $? ;;
esac
