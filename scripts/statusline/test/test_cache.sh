#!/usr/bin/env bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATUSLINE="$SCRIPT_DIR/../bin/statusline.sh"

ALLSTATS_CACHE=/tmp/claude/cache-all-stats.json
ALLSTATS_INDEX=/tmp/claude/cache-all-stats-index.json
ALLSTATS_CACHE_BACKUP=$(mktemp)
ALLSTATS_INDEX_BACKUP=$(mktemp)
ALLSTATS_CACHE_HAD_FILE=false
ALLSTATS_INDEX_HAD_FILE=false
mkdir -p /tmp/claude 2>/dev/null || true
if [ -f "$ALLSTATS_CACHE" ]; then
    ALLSTATS_CACHE_HAD_FILE=true
    cp "$ALLSTATS_CACHE" "$ALLSTATS_CACHE_BACKUP"
fi
if [ -f "$ALLSTATS_INDEX" ]; then
    ALLSTATS_INDEX_HAD_FILE=true
    cp "$ALLSTATS_INDEX" "$ALLSTATS_INDEX_BACKUP"
fi
restore_allstats_cache() {
    if $ALLSTATS_CACHE_HAD_FILE; then
        mv -f "$ALLSTATS_CACHE_BACKUP" "$ALLSTATS_CACHE"
    else
        rm -f "$ALLSTATS_CACHE_BACKUP" "$ALLSTATS_CACHE"
    fi
    if $ALLSTATS_INDEX_HAD_FILE; then
        mv -f "$ALLSTATS_INDEX_BACKUP" "$ALLSTATS_INDEX"
    else
        rm -f "$ALLSTATS_INDEX_BACKUP" "$ALLSTATS_INDEX"
    fi
}
trap restore_allstats_cache EXIT

iso_to_epoch() {
    local iso_str="$1"
    local epoch stripped
    epoch=$(date -d "${iso_str}" +%s 2>/dev/null)
    [ -n "$epoch" ] && echo "$epoch" && return 0
    stripped="${iso_str%%.*}"; stripped="${stripped%%Z}"; stripped="${stripped%%+*}"
    stripped="${stripped%%-[0-9][0-9]:[0-9][0-9]}"
    if [[ "$iso_str" == *"Z"* ]] || [[ "$iso_str" == *"+00:00"* ]]; then
        epoch=$(env TZ=UTC date -d "${stripped/T/ }" +%s 2>/dev/null)
    else
        epoch=$(date -d "${stripped/T/ }" +%s 2>/dev/null)
    fi
    [ -n "$epoch" ] && echo "$epoch" && return 0
    return 1
}

red='\033[38;2;255;85;85m'; green='\033[38;2;0;175;80m'
orange='\033[38;2;255;176;85m'; yellow='\033[38;2;230;200;0m'
white='\033[38;2;220;220;220m'; dim='\033[2m'; reset='\033[0m'

color_for_pct() {
    local pct=$1
    if   [ "$pct" -ge 90 ]; then printf "$red"
    elif [ "$pct" -ge 70 ]; then printf "$yellow"
    elif [ "$pct" -ge 50 ]; then printf "$orange"
    else printf "$green"; fi
}

build_bar() {
    local pct=$1 width=$2 filled empty bar_color fs="" es=""
    [ "$pct" -lt 0 ] 2>/dev/null && pct=0
    [ "$pct" -gt 100 ] 2>/dev/null && pct=100
    filled=$(( pct * width / 100 )); empty=$(( width - filled ))
    bar_color=$(color_for_pct "$pct")
    for ((i=0; i<filled; i++)); do fs+="●"; done
    for ((i=0; i<empty; i++)); do es+="○"; done
    printf "${bar_color}${fs}${dim}${es}${reset}"
}

eval "$(sed -n '/^_HUD_DEDUP_JQ=/,/^build_cache_lines "/{/^build_cache_lines "/!p;}' "$STATUSLINE")"
if ! declare -f format_tokens >/dev/null 2>&1; then
    echo "ERROR: failed to source cache functions from $STATUSLINE" >&2; exit 1
fi

PASS=0; FAIL=0
assert_eq() {
    local desc="$1" got="$2" want="$3"
    if [ "$got" = "$want" ]; then
        echo "PASS: $desc"; PASS=$(( PASS + 1 ))
    else
        echo "FAIL: $desc"; echo "  got:  '$got'"; echo "  want: '$want'"; FAIL=$(( FAIL + 1 ))
    fi
}

assert_eq "format 0"       "$(format_tokens 0)"       "0"
assert_eq "format 999"     "$(format_tokens 999)"     "999"
assert_eq "format 1000"    "$(format_tokens 1000)"    "1k"
assert_eq "format 45321"   "$(format_tokens 45321)"   "45k"
assert_eq "format 1000000" "$(format_tokens 1000000)" "1.0M"
assert_eq "format 1234567" "$(format_tokens 1234567)" "1.2M"
assert_eq "format empty"   "$(format_tokens '')"      "0"
assert_eq "format bad"     "$(format_tokens abc)"     "0"
assert_eq "format 999999999"  "$(format_tokens 999999999)"  "1000.0M"
assert_eq "format 1000000000" "$(format_tokens 1000000000)" "1.0B"
assert_eq "format 2500000000" "$(format_tokens 2500000000)" "2.5B"

assert_eq "usd 0"       "$(format_usd 0)"        "0.0000"
assert_eq "usd 0.0876"  "$(format_usd 0.0876)"   "0.0876"
assert_eq "usd 69.465"  "$(format_usd 69.4650)"  "69.4650"
assert_eq "usd 999"     "$(format_usd 999)"      "999.0000"
assert_eq "usd 1000"    "$(format_usd 1000)"     "1.0K"
assert_eq "usd 1500"    "$(format_usd 1500)"     "1.5K"
assert_eq "usd 1234567" "$(format_usd 1234567)"  "1.2M"
assert_eq "usd 2.5e9"   "$(format_usd 2500000000)" "2.5B"

MODEL_PRICES_TSV="$SCRIPT_DIR/../../lanes/lib/model-prices.tsv"

get_model_savings_rate "claude-fable-5-2"
assert_eq "fable 5.2 read_savings_rate"   "$read_savings_rate"   "0.00000780"
assert_eq "fable 5.2 write_overhead_rate" "$write_overhead_rate" "0.00000800"
assert_eq "fable 5.2 model_rate_known"    "$model_rate_known"    "1"

get_model_savings_rate "claude-fable-5-1"
assert_eq "fable 5.1 read_savings_rate"   "$read_savings_rate"   "0.00000975"
assert_eq "fable 5.1 write_overhead_rate" "$write_overhead_rate" "0.00001000"

get_model_savings_rate "claude-opus-5-5"
assert_eq "opus 5.5 read_savings_rate"   "$read_savings_rate"   "0.00000380"
assert_eq "opus 5.5 write_overhead_rate" "$write_overhead_rate" "0.00000400"
assert_eq "opus 5.5 model_rate_known"    "$model_rate_known"    "1"

get_model_savings_rate "claude-sonnet-5-5"
assert_eq "sonnet 5.5 read_savings_rate"   "$read_savings_rate"   "0.00000190"
assert_eq "sonnet 5.5 write_overhead_rate" "$write_overhead_rate" "0.00000200"

get_model_savings_rate "claude-haiku-5-5" 100000
assert_eq "haiku 5.5 at 100000 read_savings_rate"   "$read_savings_rate"   "0.00000009"
assert_eq "haiku 5.5 at 100000 write_overhead_rate" "$write_overhead_rate" "0.00000010"

get_model_savings_rate "claude-haiku-5-5" 100001
assert_eq "haiku 5.5 at 100001 read_savings_rate"   "$read_savings_rate"   "0.00000045"
assert_eq "haiku 5.5 at 100001 write_overhead_rate" "$write_overhead_rate" "0.00000050"
assert_eq "haiku 5.5 at 100001 model_rate_known"    "$model_rate_known"    "1"

current=150000
get_model_savings_rate "claude-haiku-5-5"
assert_eq "haiku 5.5 tier follows the call's prompt size" "$read_savings_rate" "0.00000045"
unset current

get_model_savings_rate "claude-sonnet-4-6"
assert_eq "an old model has no row: model_rate_known" "$model_rate_known" "0"
assert_eq "an old model has no row: read_savings_rate" "$read_savings_rate" "0.00000000"
assert_eq "an old model has no row: write_overhead_rate" "$write_overhead_rate" "0.00000000"

get_model_savings_rate "gpt-5.5"
assert_eq "gpt-5 has no row: model_rate_known" "$model_rate_known" "0"
assert_eq "gpt-5 has no row: read_savings_rate" "$read_savings_rate" "0.00000000"

get_model_savings_rate "unknown-model"
assert_eq "unknown model: model_rate_known flags the guess" "$model_rate_known" "0"
assert_eq "unknown model: read_savings_rate is not a guessed price" "$read_savings_rate" "0.00000000"

PRICES_REAL="$MODEL_PRICES_TSV"
MODEL_PRICES_TSV="$SCRIPT_DIR/no-such-model-prices.tsv"
get_model_savings_rate "claude-opus-5-5"
assert_eq "missing tsv: model_rate_known" "$model_rate_known" "0"
assert_eq "missing tsv: read_savings_rate" "$read_savings_rate" "0.00000000"
MODEL_PRICES_TSV="$PRICES_REAL"

PROBE_SH=$'trap \'printf "\\nPRICES=%s\\n" "$MODEL_PRICES_TSV"\' EXIT; source "$1"'
PROBE_HOME=$(mktemp -d) || exit 1
STATUSLINE_PRICES=$(printf '%s' '{"model":{"display_name":"T","id":"claude-opus-5-5"}}' \
    | HOME="$PROBE_HOME" bash -c "$PROBE_SH" _ "$STATUSLINE" 2>/dev/null | sed -n 's/^PRICES=//p')
rm -rf "$PROBE_HOME"
MODEL_PRICES_TSV="$STATUSLINE_PRICES"
get_model_savings_rate "claude-opus-5-5"
assert_eq "the path statusline.sh sets reaches a tsv that prices a known model" "$model_rate_known" "1"
MODEL_PRICES_TSV="$PRICES_REAL"

NOW=$(date +%s)

WROTE_30M_AGO=$(date -d "@$(( NOW - 1800 ))" -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null \
    || date -u -r $(( NOW - 1800 )) +"%Y-%m-%dT%H:%M:%SZ")
compute_cache_ttl "$WROTE_30M_AGO" 3600
if [ "$cache_ttl_pct" -ge 45 ] && [ "$cache_ttl_pct" -le 55 ]; then
    echo "PASS: 1h cache 30m ago pct ~50% (got ${cache_ttl_pct}%)"; PASS=$(( PASS + 1 ))
else
    echo "FAIL: 1h cache 30m ago pct want 45-55%, got ${cache_ttl_pct}%"; FAIL=$(( FAIL + 1 ))
fi
if [ "$cache_ttl_str" != "expired" ] && [ -n "$cache_ttl_str" ]; then
    echo "PASS: 1h cache 30m ago not expired (got $cache_ttl_str)"; PASS=$(( PASS + 1 ))
else
    echo "FAIL: 1h cache 30m ago should not be expired, got '$cache_ttl_str'"; FAIL=$(( FAIL + 1 ))
fi

WROTE_6M_AGO=$(date -d "@$(( NOW - 360 ))" -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null \
    || date -u -r $(( NOW - 360 )) +"%Y-%m-%dT%H:%M:%SZ")
compute_cache_ttl "$WROTE_6M_AGO" 300
assert_eq "5m cache expired str" "$cache_ttl_str" "expired"
assert_eq "5m cache expired pct" "$cache_ttl_pct" "0"

compute_cache_ttl "" 3600
assert_eq "empty iso: ttl_str empty" "$cache_ttl_str" ""

compute_cache_ttl "null" 3600
assert_eq "null iso: ttl_str empty" "$cache_ttl_str" ""

WROTE_2S_AGO=$(date -d "@$(( NOW - 2 ))" -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null \
    || date -u -r $(( NOW - 2 )) +"%Y-%m-%dT%H:%M:%SZ")
compute_cache_ttl "$WROTE_2S_AGO" 3600
if [ "$cache_ttl_pct" -ge 99 ]; then
    echo "PASS: fresh 1h write pct>=99 (got ${cache_ttl_pct}%)"; PASS=$(( PASS + 1 ))
else
    echo "FAIL: fresh write want pct>=99, got ${cache_ttl_pct}%"; FAIL=$(( FAIL + 1 ))
fi

TMPDIR_TEST=$(mktemp -d)
TRANSCRIPT="$TMPDIR_TEST/session.jsonl"

cat > "$TRANSCRIPT" <<'EOF'
{"type":"user","message":{"role":"user","content":"hello"}}
{"type":"assistant","timestamp":"2026-05-16T10:00:00.000Z","message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":100,"cache_creation_input_tokens":5000,"cache_read_input_tokens":0,"output_tokens":50,"cache_creation":{"ephemeral_1h_input_tokens":5000,"ephemeral_5m_input_tokens":0}}}}
{"type":"assistant","timestamp":"2026-05-16T10:05:00.000Z","message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":50,"cache_creation_input_tokens":0,"cache_read_input_tokens":18000,"output_tokens":80,"cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":0}}}}
{"type":"assistant","timestamp":"2026-05-16T10:10:00.000Z","message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":20,"cache_creation_input_tokens":2000,"cache_read_input_tokens":22000,"output_tokens":60,"cache_creation":{"ephemeral_1h_input_tokens":2000,"ephemeral_5m_input_tokens":0}}}}
EOF

read_session_cache_stats "$TRANSCRIPT"
assert_eq "sess_reads"   "$sess_reads"   "40000"
assert_eq "sess_writes"  "$sess_writes"  "7000"
assert_eq "sess_inputs"  "$sess_inputs"  "170"
assert_eq "last_1h_iso"  "$last_1h_iso"  "2026-05-16T10:10:00.000Z"
assert_eq "last_5m_iso"  "$last_5m_iso"  ""

read_session_cache_stats "/nonexistent/path.jsonl"
assert_eq "missing file reads"  "$sess_reads"  "0"
assert_eq "missing file writes" "$sess_writes" "0"

read_session_cache_stats ""
assert_eq "empty path reads"  "$sess_reads"  "0"

rm -rf "$TMPDIR_TEST"

TMPDIR_ALL=$(mktemp -d)

mkdir -p "$TMPDIR_ALL/.claude/projects/proj-a" "$TMPDIR_ALL/.claude/projects/proj-b"
cat > "$TMPDIR_ALL/.claude/projects/proj-a/sess1.jsonl" <<'EOF'
{"type":"assistant","timestamp":"2026-05-16T09:00:00.000Z","message":{"usage":{"input_tokens":200,"cache_creation_input_tokens":10000,"cache_read_input_tokens":5000,"output_tokens":100}}}
EOF
cat > "$TMPDIR_ALL/.claude/projects/proj-b/sess2.jsonl" <<'EOF'
{"type":"assistant","timestamp":"2026-05-16T10:00:00.000Z","message":{"usage":{"input_tokens":50,"cache_creation_input_tokens":3000,"cache_read_input_tokens":30000,"output_tokens":40}}}
EOF

mkdir -p /tmp/claude
echo '{"reads":35000,"writes":13000,"inputs":250}' > /tmp/claude/cache-all-stats.json

HOME="$TMPDIR_ALL" read_all_sessions_cache_stats
assert_eq "all_reads"  "$all_reads"  "35000"
assert_eq "all_writes" "$all_writes" "13000"
assert_eq "all_inputs" "$all_inputs" "250"

rm -rf "$TMPDIR_ALL"

TMPDIR_BL=$(mktemp -d)
BL_TRANSCRIPT="$TMPDIR_BL/sess.jsonl"
NOW_ISO=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

cat > "$BL_TRANSCRIPT" <<EOF
{"type":"assistant","timestamp":"${NOW_ISO}","message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":100,"cache_creation_input_tokens":5000,"cache_read_input_tokens":20000,"output_tokens":50,"cache_creation":{"ephemeral_1h_input_tokens":5000,"ephemeral_5m_input_tokens":0}}}}
EOF

mkdir -p "$TMPDIR_BL/.claude/projects/test"
cp "$BL_TRANSCRIPT" "$TMPDIR_BL/.claude/projects/test/sess.jsonl"
rm -f /tmp/claude/cache-all-stats.json

HOME="$TMPDIR_BL" build_cache_lines "$BL_TRANSCRIPT" "claude-sonnet-4-6" "0.05"

plain=$(printf "%b" "$cache_lines" | sed 's/\x1b\[[0-9;]*m//g')

echo "$plain" | grep -q "session" && { echo "PASS: session line present"; PASS=$(( PASS + 1 )); } || \
    { echo "FAIL: session line missing"; FAIL=$(( FAIL + 1 )); }
echo "$plain" | grep -q "r:20k" && { echo "PASS: reads shown as 20k"; PASS=$(( PASS + 1 )); } || \
    { echo "FAIL: reads not 20k in: $plain"; FAIL=$(( FAIL + 1 )); }
echo "$plain" | grep -q "w:5k" && { echo "PASS: writes shown as 5k"; PASS=$(( PASS + 1 )); } || \
    { echo "FAIL: writes not 5k"; FAIL=$(( FAIL + 1 )); }
echo "$plain" | grep -q "hit:" && { echo "PASS: hit rate present"; PASS=$(( PASS + 1 )); } || \
    { echo "FAIL: hit rate missing"; FAIL=$(( FAIL + 1 )); }
echo "$plain" | grep -q "cache" && { echo "PASS: TTL line present"; PASS=$(( PASS + 1 )); } || \
    { echo "FAIL: TTL line missing"; FAIL=$(( FAIL + 1 )); }
echo "$plain" | grep -q "cost" && { echo "PASS: cost present"; PASS=$(( PASS + 1 )); } || \
    { echo "FAIL: cost missing"; FAIL=$(( FAIL + 1 )); }

rm -rf "$TMPDIR_BL"

TMPDIR_RB=$(mktemp -d)
RB_PROJ="$TMPDIR_RB/.claude/projects"
mkdir -p "$RB_PROJ/proj-a" "$RB_PROJ/proj-b"
cat > "$RB_PROJ/proj-a/s1.jsonl" <<'EOF'
{"type":"assistant","message":{"usage":{"input_tokens":100,"cache_creation_input_tokens":1000,"cache_read_input_tokens":2000}}}
EOF
cat > "$RB_PROJ/proj-b/s2.jsonl" <<'EOF'
{"type":"assistant","message":{"usage":{"input_tokens":50,"cache_creation_input_tokens":3000,"cache_read_input_tokens":4000}}}
EOF
RB_CACHE="$TMPDIR_RB/cache.json"
RB_INDEX="$TMPDIR_RB/index.json"

rebuild_all_sessions_index "$RB_PROJ" "$RB_CACHE" "$RB_INDEX" || true
assert_eq "rebuild totals reads"   "$(jq -r '.reads'  "$RB_CACHE" 2>/dev/null)" "6000"
assert_eq "rebuild totals writes"  "$(jq -r '.writes' "$RB_CACHE" 2>/dev/null)" "4000"
assert_eq "rebuild totals inputs"  "$(jq -r '.inputs' "$RB_CACHE" 2>/dev/null)" "150"
assert_eq "rebuild index has 2 files" "$(jq -r 'length' "$RB_INDEX" 2>/dev/null)" "2"

sleep 1
cat > "$RB_PROJ/proj-a/s3.jsonl" <<'EOF'
{"type":"assistant","message":{"usage":{"input_tokens":10,"cache_creation_input_tokens":500,"cache_read_input_tokens":700}}}
EOF
rebuild_all_sessions_index "$RB_PROJ" "$RB_CACHE" "$RB_INDEX" || true
assert_eq "incremental reads include new file"  "$(jq -r '.reads'  "$RB_CACHE" 2>/dev/null)" "6700"
assert_eq "incremental writes include new file" "$(jq -r '.writes' "$RB_CACHE" 2>/dev/null)" "4500"
assert_eq "incremental index has 3 files" "$(jq -r 'length' "$RB_INDEX" 2>/dev/null)" "3"

rm -f "$RB_PROJ/proj-b/s2.jsonl"
rebuild_all_sessions_index "$RB_PROJ" "$RB_CACHE" "$RB_INDEX" || true
assert_eq "deleted file removed from reads" "$(jq -r '.reads' "$RB_CACHE" 2>/dev/null)" "2700"
assert_eq "deleted index has 2 files" "$(jq -r 'length' "$RB_INDEX" 2>/dev/null)" "2"

rm -rf "$TMPDIR_RB"

TMPDIR_BF=$(mktemp -d)
BF_PROJ="$TMPDIR_BF/.claude/projects"
mkdir -p "$BF_PROJ/proj-old" "$BF_PROJ/proj-active"
BF_CACHE="$TMPDIR_BF/cache.json"
BF_INDEX="$TMPDIR_BF/index.json"

cat > "$BF_PROJ/proj-old/hist.jsonl" <<'EOF'
{"type":"assistant","message":{"usage":{"input_tokens":11,"cache_creation_input_tokens":1111,"cache_read_input_tokens":9999}}}
EOF
touch -d "@$(( $(date +%s) - 86400 ))" "$BF_PROJ/proj-old/hist.jsonl" 2>/dev/null \
    || touch -t "$(date -r "$(( $(date +%s) - 86400 ))" +%Y%m%d%H%M.%S 2>/dev/null)" "$BF_PROJ/proj-old/hist.jsonl" 2>/dev/null

cat > "$BF_PROJ/proj-active/cur.jsonl" <<'EOF'
{"type":"assistant","message":{"usage":{"input_tokens":5,"cache_creation_input_tokens":500,"cache_read_input_tokens":700}}}
EOF
echo '{"'"$BF_PROJ"'/proj-active/cur.jsonl":{"reads":700,"writes":500,"inputs":5}}' > "$BF_INDEX"
echo '{"reads":700,"writes":500,"inputs":5}' > "$BF_CACHE"
touch "$BF_INDEX"

rebuild_all_sessions_index "$BF_PROJ" "$BF_CACHE" "$BF_INDEX" || true
assert_eq "backfill: historical reads folded into total"  "$(jq -r '.reads'  "$BF_CACHE" 2>/dev/null)" "10699"
assert_eq "backfill: historical writes folded into total" "$(jq -r '.writes' "$BF_CACHE" 2>/dev/null)" "1611"
assert_eq "backfill: index now has both files"            "$(jq -r 'length'  "$BF_INDEX" 2>/dev/null)" "2"

TMPDIR_BF0=$(mktemp -d)
BF0_PROJ="$TMPDIR_BF0/.claude/projects"
mkdir -p "$BF0_PROJ/proj-old" "$BF0_PROJ/proj-active"
cat > "$BF0_PROJ/proj-old/hist.jsonl" <<'EOF'
{"type":"assistant","message":{"usage":{"input_tokens":11,"cache_creation_input_tokens":1111,"cache_read_input_tokens":9999}}}
EOF
touch -d "@$(( $(date +%s) - 86400 ))" "$BF0_PROJ/proj-old/hist.jsonl" 2>/dev/null \
    || touch -t "$(date -r "$(( $(date +%s) - 86400 ))" +%Y%m%d%H%M.%S 2>/dev/null)" "$BF0_PROJ/proj-old/hist.jsonl" 2>/dev/null
cat > "$BF0_PROJ/proj-active/cur.jsonl" <<'EOF'
{"type":"assistant","message":{"usage":{"input_tokens":5,"cache_creation_input_tokens":500,"cache_read_input_tokens":700}}}
EOF
echo '{"'"$BF0_PROJ"'/proj-active/cur.jsonl":{"reads":700,"writes":500,"inputs":5}}' > "$TMPDIR_BF0/index.json"
echo '{"reads":700,"writes":500,"inputs":5}' > "$TMPDIR_BF0/cache.json"
touch "$TMPDIR_BF0/index.json"
HIMMEL_STATUSLINE_BACKFILL_MAX=0 rebuild_all_sessions_index "$BF0_PROJ" "$TMPDIR_BF0/cache.json" "$TMPDIR_BF0/index.json" || true
assert_eq "backfill disabled (MAX=0): historical file stays excluded" "$(jq -r '.reads' "$TMPDIR_BF0/cache.json" 2>/dev/null)" "700"
rm -rf "$TMPDIR_BF0"

rm -rf "$TMPDIR_BF"

TMPDIR_T1=$(mktemp -d)
mkdir -p "$TMPDIR_T1/.claude/projects/x"
NOW2=$(date +%s)
ISO_NOW=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
ISO_6M_AGO=$(date -d "@$(( NOW2 - 360 ))" -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null \
    || date -u -r $(( NOW2 - 360 )) +"%Y-%m-%dT%H:%M:%SZ")
ISO_1M_AGO=$(date -d "@$(( NOW2 - 60 ))" -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null \
    || date -u -r $(( NOW2 - 60 )) +"%Y-%m-%dT%H:%M:%SZ")

T1_TX="$TMPDIR_T1/sess.jsonl"
cat > "$T1_TX" <<EOF
{"type":"assistant","timestamp":"${ISO_6M_AGO}","message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":10,"cache_creation_input_tokens":100,"cache_read_input_tokens":0,"cache_creation":{"ephemeral_5m_input_tokens":100,"ephemeral_1h_input_tokens":0}}}}
{"type":"assistant","timestamp":"${ISO_NOW}","message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":20,"cache_creation_input_tokens":5000,"cache_read_input_tokens":1000,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":5000}}}}
EOF
rm -f /tmp/claude/cache-all-stats.json /tmp/claude/cache-all-stats-index.json
HOME="$TMPDIR_T1" build_cache_lines "$T1_TX" "claude-sonnet-4-6" ""
plain1=$(printf "%b" "$cache_lines" | sed 's/\x1b\[[0-9;]*m//g')
if echo "$plain1" | grep -q "5m-cache"; then
    echo "FAIL: expired 5m tier shown while 1h live"; echo "  got: $plain1"; FAIL=$(( FAIL + 1 ))
else
    echo "PASS: expired 5m tier hidden while 1h live"; PASS=$(( PASS + 1 ))
fi
echo "$plain1" | grep -q "cache" && { echo "PASS: live 1h tier shown"; PASS=$(( PASS + 1 )); } || \
    { echo "FAIL: live 1h tier missing in: $plain1"; FAIL=$(( FAIL + 1 )); }

T1_TX2="$TMPDIR_T1/sess2.jsonl"
cat > "$T1_TX2" <<EOF
{"type":"assistant","timestamp":"${ISO_1M_AGO}","message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":10,"cache_creation_input_tokens":100,"cache_read_input_tokens":0,"cache_creation":{"ephemeral_5m_input_tokens":100,"ephemeral_1h_input_tokens":0}}}}
{"type":"assistant","timestamp":"${ISO_NOW}","message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":20,"cache_creation_input_tokens":5000,"cache_read_input_tokens":1000,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":5000}}}}
EOF
rm -f /tmp/claude/cache-all-stats.json /tmp/claude/cache-all-stats-index.json
HOME="$TMPDIR_T1" build_cache_lines "$T1_TX2" "claude-sonnet-4-6" ""
plain2=$(printf "%b" "$cache_lines" | sed 's/\x1b\[[0-9;]*m//g')
echo "$plain2" | grep -q "1h-cache" && { echo "PASS: both-live shows 1h-cache label"; PASS=$(( PASS + 1 )); } || \
    { echo "FAIL: 1h-cache label missing when both live: $plain2"; FAIL=$(( FAIL + 1 )); }
echo "$plain2" | grep -q "5m-cache" && { echo "PASS: both-live shows 5m-cache label"; PASS=$(( PASS + 1 )); } || \
    { echo "FAIL: 5m-cache label missing when both live: $plain2"; FAIL=$(( FAIL + 1 )); }

rm -rf "$TMPDIR_T1"

USAGE_CACHE=/tmp/claude/statusline-usage-cache.json
USAGE_BACKUP=$(mktemp)
SL_ERR=$(mktemp)
USAGE_HAD_FILE=false
if [ -f "$USAGE_CACHE" ]; then
    USAGE_HAD_FILE=true
    cp "$USAGE_CACHE" "$USAGE_BACKUP"
fi
restore_usage_cache() {
    if $USAGE_HAD_FILE; then
        mv -f "$USAGE_BACKUP" "$USAGE_CACHE"
    else
        rm -f "$USAGE_CACHE" "$USAGE_BACKUP"
    fi
    rm -f "$SL_ERR"
}
trap 'restore_usage_cache; restore_allstats_cache' EXIT

run_statusline() {
    printf '%s' "$1" | bash "$STATUSLINE" >/dev/null 2>"$SL_ERR" || true
}
fail_with_stderr() {
    echo "FAIL: $1"
    [ -s "$SL_ERR" ] && sed 's/^/  stderr: /' "$SL_ERR"
    FAIL=$(( FAIL + 1 ))
}
age_cache() {
    local past=$(( $(date +%s) - 3600 ))
    touch -d "@${past}" "$USAGE_CACHE" 2>/dev/null \
        || touch -t "$(date -r "$past" +%Y%m%d%H%M.%S)" "$USAGE_CACHE"
}

rm -f "$USAGE_CACHE"
RESET_EPOCH=$(( NOW + 7200 ))
WANT_ISO=$(date -u -d "@$RESET_EPOCH" +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null \
    || date -u -r "$RESET_EPOCH" +"%Y-%m-%dT%H:%M:%SZ")
PAYLOAD_FULL=$(printf '{"model":{"display_name":"T","id":"claude-sonnet-4-6"},"cwd":"/tmp","rate_limits":{"five_hour":{"used_percentage":42.7,"resets_at":%s},"seven_day":{"used_percentage":63.2,"resets_at":%s}}}' \
    "$RESET_EPOCH" "$RESET_EPOCH")
run_statusline "$PAYLOAD_FULL"

if [ -f "$USAGE_CACHE" ]; then
    assert_eq "stdin rates: five_hour.utilization cached" \
        "$(jq -r '.five_hour.utilization' "$USAGE_CACHE")" "42.7"
    assert_eq "stdin rates: utilization is a JSON number" \
        "$(jq -r '.five_hour.utilization | type' "$USAGE_CACHE")" "number"
    assert_eq "stdin rates: seven_day.utilization cached" \
        "$(jq -r '.seven_day.utilization' "$USAGE_CACHE")" "63.2"
    assert_eq "stdin rates: five_hour.resets_at stored as ISO" \
        "$(jq -r '.five_hour.resets_at' "$USAGE_CACHE")" "$WANT_ISO"
    assert_eq "stdin rates: seven_day.resets_at stored as ISO" \
        "$(jq -r '.seven_day.resets_at' "$USAGE_CACHE")" "$WANT_ISO"
else
    fail_with_stderr "stdin rates did not create usage cache"
fi

if [ -f "$USAGE_CACHE" ]; then
    MTIME_BEFORE=$(stat -c %Y "$USAGE_CACHE" 2>/dev/null || stat -f %m "$USAGE_CACHE")
    run_statusline "${PAYLOAD_FULL/42.7/55.5}"
    MTIME_AFTER=$(stat -c %Y "$USAGE_CACHE" 2>/dev/null || stat -f %m "$USAGE_CACHE")
    assert_eq "throttle: mtime unchanged within 60s" "$MTIME_AFTER" "$MTIME_BEFORE"
    assert_eq "throttle: utilization unchanged within 60s" \
        "$(jq -r '.five_hour.utilization' "$USAGE_CACHE")" "42.7"
fi

printf '{"five_hour":{"utilization":1,"resets_at":null},"seven_day":{"utilization":63.2,"resets_at":"%s"},"extra_usage":{"is_enabled":true}}' \
    "$WANT_ISO" > "$USAGE_CACHE"
age_cache
PAYLOAD_FH_ONLY='{"model":{"display_name":"T","id":"claude-sonnet-4-6"},"cwd":"/tmp","rate_limits":{"five_hour":{"used_percentage":48.1,"resets_at":'"$RESET_EPOCH"'}}}'
run_statusline "$PAYLOAD_FH_ONLY"
assert_eq "merge: five_hour updated from stdin" \
    "$(jq -r '.five_hour.utilization' "$USAGE_CACHE")" "48.1"
assert_eq "merge: extra_usage preserved across stdin write" \
    "$(jq -r '.extra_usage.is_enabled' "$USAGE_CACHE")" "true"
assert_eq "merge: prior seven_day retained when stdin lacks it" \
    "$(jq -r '.seven_day.utilization' "$USAGE_CACHE")" "63.2"

printf 'not json{{{' > "$USAGE_CACHE"
age_cache
run_statusline "$PAYLOAD_FULL"
if jq -e 'type == "object"' "$USAGE_CACHE" >/dev/null 2>&1; then
    assert_eq "heal invalid-JSON prev: five_hour written" \
        "$(jq -r '.five_hour.utilization' "$USAGE_CACHE")" "42.7"
else
    fail_with_stderr "invalid-JSON cache not healed to an object"
fi

printf '"just a string"' > "$USAGE_CACHE"
age_cache
run_statusline "$PAYLOAD_FULL"
if jq -e 'type == "object"' "$USAGE_CACHE" >/dev/null 2>&1; then
    assert_eq "heal non-object prev: five_hour written" \
        "$(jq -r '.five_hour.utilization' "$USAGE_CACHE")" "42.7"
else
    fail_with_stderr "non-object cache not healed to an object"
fi

rm -f "$USAGE_CACHE"
PAYLOAD_BAD_SD='{"model":{"display_name":"T","id":"claude-sonnet-4-6"},"cwd":"/tmp","rate_limits":{"five_hour":{"used_percentage":42.7,"resets_at":'"$RESET_EPOCH"'},"seven_day":{"used_percentage":"63%","resets_at":'"$RESET_EPOCH"'}}}'
run_statusline "$PAYLOAD_BAD_SD"
assert_eq "per-field guard: valid five_hour cached despite bad seven_day" \
    "$(jq -r '.five_hour.utilization' "$USAGE_CACHE" 2>/dev/null)" "42.7"
assert_eq "per-field guard: bad seven_day stored as null, not aborted" \
    "$(jq -r '.seven_day.utilization' "$USAGE_CACHE" 2>/dev/null)" "null"

mkdate() { date -d "$1" +%s 2>/dev/null || date -j -f "%Y-%m-%d %H:%M:%S" "$1" +%s; }
NOW_WED=$(mkdate "2026-06-24 12:00:00")

HIMMEL_STATUSLINE_NOW="$NOW_WED" resolve_window week
assert_eq "week window_start = Monday 00:00" "$window_start" "$(mkdate "2026-06-22 00:00:00")"
assert_eq "week window spans exactly 7 days"  "$(( window_end - window_start ))" "604800"
assert_eq "week window_id labelled by Monday"  "$window_id" "week-20260622"

HIMMEL_STATUSLINE_NOW="$NOW_WED" resolve_window month
assert_eq "month window_start = 1st 00:00"   "$window_start" "$(mkdate "2026-06-01 00:00:00")"
assert_eq "month window_end = next 1st 00:00" "$window_end"   "$(mkdate "2026-07-01 00:00:00")"
assert_eq "month window_id"                   "$window_id"    "month-202606"

resolve_window all
assert_eq "all window_id keeps legacy name" "$window_id"    "all-stats"
assert_eq "all window_start unbounded"      "$window_start" "0"

RW_ERR=$(mktemp)
HIMMEL_STATUSLINE_NOW="$NOW_WED" resolve_window "year" 2>"$RW_ERR"
assert_eq "invalid period → all-stats window" "$window_id"    "all-stats"
assert_eq "invalid period → start 0"          "$window_start" "0"
grep -q "falling back to all" "$RW_ERR" \
    && { echo "PASS: invalid period warns on stderr"; PASS=$(( PASS + 1 )); } \
    || { echo "FAIL: invalid period emitted no stderr warning"; FAIL=$(( FAIL + 1 )); }
rm -f "$RW_ERR"

SUN_LATE=$(mkdate "2026-06-21 23:59:00")
MON_EARLY=$(mkdate "2026-06-22 00:01:00")
HIMMEL_STATUSLINE_NOW="$SUN_LATE"  resolve_window week; WID_SUN="$window_id"
HIMMEL_STATUSLINE_NOW="$MON_EARLY" resolve_window week; WID_MON="$window_id"
if [ "$WID_SUN" != "$WID_MON" ]; then
    echo "PASS: week window_id resets at Monday boundary ($WID_SUN → $WID_MON)"; PASS=$(( PASS + 1 ))
else
    echo "FAIL: week window_id did not reset across Monday ($WID_SUN)"; FAIL=$(( FAIL + 1 ))
fi
WED_SAME=$(mkdate "2026-06-24 09:00:00")
HIMMEL_STATUSLINE_NOW="$WED_SAME" resolve_window week; WID_SAME="$window_id"
assert_eq "same-week now keeps one window_id (cache reused)" "$WID_SAME" "$WID_MON"

TMPDIR_WIN=$(mktemp -d)
WP="$TMPDIR_WIN/.claude/projects"
mkdir -p "$WP/proj"
cat > "$WP/proj/s.jsonl" <<'EOF'
{"type":"assistant","timestamp":"2026-05-10T10:00:00.000Z","message":{"usage":{"input_tokens":1,"cache_creation_input_tokens":111,"cache_read_input_tokens":222}}}
{"type":"assistant","timestamp":"2026-06-05T10:00:00.000Z","message":{"usage":{"input_tokens":2,"cache_creation_input_tokens":1000,"cache_read_input_tokens":2000}}}
{"type":"assistant","timestamp":"2026-06-20T10:00:00.000Z","message":{"usage":{"input_tokens":3,"cache_creation_input_tokens":3000,"cache_read_input_tokens":4000}}}
EOF
JUN_S=$(mkdate "2026-06-01 00:00:00"); JUN_E=$(mkdate "2026-07-01 00:00:00")
W_CACHE="$TMPDIR_WIN/c.json"; W_INDEX="$TMPDIR_WIN/i.json"
rebuild_all_sessions_index "$WP" "$W_CACHE" "$W_INDEX" "$JUN_S" "$JUN_E" || true
assert_eq "windowed reads = June messages only"  "$(jq -r '.reads'  "$W_CACHE" 2>/dev/null)" "6000"
assert_eq "windowed writes = June messages only" "$(jq -r '.writes' "$W_CACHE" 2>/dev/null)" "4000"
assert_eq "windowed inputs = June messages only" "$(jq -r '.inputs' "$W_CACHE" 2>/dev/null)" "5"

MAY_S=$(mkdate "2026-05-01 00:00:00"); MAY_E=$(mkdate "2026-06-01 00:00:00")
W_CACHE5="$TMPDIR_WIN/c5.json"; W_INDEX5="$TMPDIR_WIN/i5.json"
rebuild_all_sessions_index "$WP" "$W_CACHE5" "$W_INDEX5" "$MAY_S" "$MAY_E" || true
assert_eq "windowed reads = May message only"  "$(jq -r '.reads'  "$W_CACHE5" 2>/dev/null)" "222"
assert_eq "windowed inputs = May message only" "$(jq -r '.inputs' "$W_CACHE5" 2>/dev/null)" "1"
rm -rf "$TMPDIR_WIN"

TMPDIR_PF=$(mktemp -d)
PF="$TMPDIR_PF/.claude/projects"; mkdir -p "$PF/proj"
WK_S=$(mkdate "2026-06-22 00:00:00")
echo '{"type":"assistant","timestamp":"2026-06-24T10:00:00.000Z","message":{"usage":{"input_tokens":7,"cache_creation_input_tokens":300,"cache_read_input_tokens":900}}}' > "$PF/proj/cur.jsonl"
touch -d "@$WK_S" "$PF/proj/cur.jsonl" 2>/dev/null \
    || touch -t "$(date -r "$WK_S" +%Y%m%d%H%M.%S 2>/dev/null)" "$PF/proj/cur.jsonl" 2>/dev/null
echo '{"type":"assistant","timestamp":"2026-05-01T10:00:00.000Z","message":{"usage":{"input_tokens":5,"cache_creation_input_tokens":5000,"cache_read_input_tokens":9999}}}' > "$PF/proj/old.jsonl"
touch -d "@$(( WK_S - 86400 ))" "$PF/proj/old.jsonl" 2>/dev/null \
    || touch -t "$(date -r "$(( WK_S - 86400 ))" +%Y%m%d%H%M.%S 2>/dev/null)" "$PF/proj/old.jsonl" 2>/dev/null
HIMMEL_STATUSLINE_NOW="$NOW_WED" resolve_window week
PF_C="$TMPDIR_PF/c.json"; PF_I="$TMPDIR_PF/i.json"
rebuild_all_sessions_index "$PF" "$PF_C" "$PF_I" "$window_start" "$window_end" || true
assert_eq "prefilter: windowed reads = in-window file only"  "$(jq -r '.reads'  "$PF_C" 2>/dev/null)" "900"
assert_eq "prefilter: windowed writes = in-window file only" "$(jq -r '.writes' "$PF_C" 2>/dev/null)" "300"
assert_eq "prefilter: windowed inputs = in-window file only" "$(jq -r '.inputs' "$PF_C" 2>/dev/null)" "7"
PF_READS=$(jq -r '.reads' "$PF_C" 2>/dev/null) || PF_READS=0
if [ "${PF_READS:-0}" -gt 0 ] 2>/dev/null; then
    echo "PASS: windowed reads non-zero (regression: timeout left it at 0)"; PASS=$(( PASS + 1 ))
else
    echo "FAIL: windowed reads is 0 — windowed aggregation regressed"; FAIL=$(( FAIL + 1 ))
fi
rm -rf "$TMPDIR_PF"

GOLDEN="$SCRIPT_DIR/golden-all-row.txt"
PRICES_SONNET46=$(mktemp) || exit 1
printf 'claude-sonnet-4-6\t3\t15\t0.30\t3.75\t6\n' > "$PRICES_SONNET46"
PRICES_REAL="$MODEL_PRICES_TSV"
if [ -f "$GOLDEN" ]; then
    MODEL_PRICES_TSV="$PRICES_SONNET46"
    TMPDIR_G=$(mktemp -d)
    mkdir -p "$TMPDIR_G/.claude/projects/test"
    G_TX="$TMPDIR_G/sess.jsonl"
    cat > "$G_TX" <<'EOF'
{"type":"assistant","timestamp":"2026-05-16T10:00:00.000Z","message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":100,"cache_creation_input_tokens":5000,"cache_read_input_tokens":20000,"output_tokens":50}}}
{"type":"assistant","timestamp":"2026-05-16T10:05:00.000Z","message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":50,"cache_creation_input_tokens":0,"cache_read_input_tokens":18000,"output_tokens":80}}}
EOF
    cp "$G_TX" "$TMPDIR_G/.claude/projects/test/sess.jsonl"
    mkdir -p /tmp/claude
    for _w in 1 2 3 4 5 6 7 8 9 10; do
        [ -d /tmp/claude/cache-all-stats-index.json.lock ] || break
        sleep 0.3
    done
    rm -f /tmp/claude/cache-all-stats-index.json
    echo '{"reads":26800000,"writes":965000,"inputs":250000}' > /tmp/claude/cache-all-stats.json
    HOME="$TMPDIR_G" HIMMEL_STATUSLINE_PERIOD=all \
        build_cache_lines "$G_TX" "claude-sonnet-4-6" "0.0400"
    GOT_RENDER=$(printf "%b" "$cache_lines")
    WANT_RENDER=$(cat "$GOLDEN")
    assert_eq "period=all bottom rows match committed golden (byte-exact)" \
        "$GOT_RENDER" "$WANT_RENDER"
    rm -rf "$TMPDIR_G"
    MODEL_PRICES_TSV="$PRICES_REAL"
else
    echo "FAIL: golden fixture $GOLDEN missing"; FAIL=$(( FAIL + 1 ))
fi

UK_NOW=$(mkdate "1999-06-16 12:00:00")
UK_WIN=/tmp/claude/cache-month-199906.json
TMPDIR_UK=$(mktemp -d)
UK_TX="$TMPDIR_UK/s.jsonl"
echo '{"type":"assistant","timestamp":"1999-06-10T10:00:00.000Z","message":{"model":"zzz-unknown","usage":{"input_tokens":100,"cache_creation_input_tokens":5000,"cache_read_input_tokens":20000,"output_tokens":50}}}' > "$UK_TX"
mkdir -p /tmp/claude
UK_HAD_WIN=false
if [ -f "$UK_WIN" ]; then UK_HAD_WIN=true; cp "$UK_WIN" "$TMPDIR_UK/win.bak"; fi
uk_restore_win() {
    [ "${UK_CLEANUP_ARMED:-0}" -eq 1 ] || return 0
    if [ "$UK_HAD_WIN" = true ] && [ -f "$TMPDIR_UK/win.bak" ]; then
        mv -f "$TMPDIR_UK/win.bak" "$UK_WIN"
    else
        rm -f "$UK_WIN"
    fi
    rm -rf "$TMPDIR_UK"
    UK_CLEANUP_ARMED=0
}
trap 'uk_restore_win; restore_usage_cache; restore_allstats_cache' EXIT
UK_CLEANUP_ARMED=1
echo '{"reads":6000,"writes":4000,"inputs":5}' > "$UK_WIN"
HOME="$TMPDIR_UK" HIMMEL_STATUSLINE_PERIOD=month HIMMEL_STATUSLINE_NOW="$UK_NOW" \
    build_cache_lines "$UK_TX" "zzz-unknown" ""
uk_sess=$(printf "%b" "$cache_lines" | sed 's/\x1b\[[0-9;]*m//g' | grep -E '^session ') || uk_sess=""
echo "$uk_sess" | grep -qE 'net [+-]\$[0-9.]+[?]' \
    && { echo "PASS: unknown model net carries ? marker: $uk_sess"; PASS=$(( PASS + 1 )); } \
    || { echo "FAIL: unknown model net missing ? marker: $uk_sess"; FAIL=$(( FAIL + 1 )); }
MODEL_PRICES_TSV="$PRICES_SONNET46"
HOME="$TMPDIR_UK" HIMMEL_STATUSLINE_PERIOD=month HIMMEL_STATUSLINE_NOW="$UK_NOW" \
    build_cache_lines "$UK_TX" "claude-sonnet-4-6" ""
MODEL_PRICES_TSV="$PRICES_REAL"
rm -f "$PRICES_SONNET46"
kn_sess=$(printf "%b" "$cache_lines" | sed 's/\x1b\[[0-9;]*m//g' | grep -E '^session ') || kn_sess=""
echo "$kn_sess" | grep -qE 'net [+-]\$[0-9.]+[?]' \
    && { echo "FAIL: recognised model net should NOT carry ? marker: $kn_sess"; FAIL=$(( FAIL + 1 )); } \
    || { echo "PASS: recognised model net has no ? marker: $kn_sess"; PASS=$(( PASS + 1 )); }
uk_restore_win

TMPDIR_LBL=$(mktemp -d)
mkdir -p "$TMPDIR_LBL/.claude/projects/p"
LBL_TX="$TMPDIR_LBL/s.jsonl"
echo '{"type":"assistant","timestamp":"2026-06-20T10:00:00.000Z","message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":5,"cache_creation_input_tokens":100,"cache_read_input_tokens":200}}}' > "$LBL_TX"
cp "$LBL_TX" "$TMPDIR_LBL/.claude/projects/p/s.jsonl"
mkdir -p /tmp/claude
echo '{"reads":6000,"writes":4000,"inputs":5}' > /tmp/claude/cache-month-202606.json
HOME="$TMPDIR_LBL" HIMMEL_STATUSLINE_PERIOD=month HIMMEL_STATUSLINE_NOW="$NOW_WED" \
    build_cache_lines "$LBL_TX" "claude-sonnet-4-6" ""
plain_lbl=$(printf "%b" "$cache_lines" | sed 's/\x1b\[[0-9;]*m//g')
echo "$plain_lbl" | grep -qE '^month ' \
    && { echo "PASS: period=month renders a 'month' label"; PASS=$(( PASS + 1 )); } \
    || { echo "FAIL: month label missing in: $plain_lbl"; FAIL=$(( FAIL + 1 )); }
echo "$plain_lbl" | grep -qE '^all ' \
    && { echo "FAIL: stale 'all' label present under period=month: $plain_lbl"; FAIL=$(( FAIL + 1 )); } \
    || { echo "PASS: no 'all' label under period=month"; PASS=$(( PASS + 1 )); }
echo "$plain_lbl" | grep -q "r:6k" \
    && { echo "PASS: month row reads from per-window cache (6k)"; PASS=$(( PASS + 1 )); } \
    || { echo "FAIL: month windowed totals missing in: $plain_lbl"; FAIL=$(( FAIL + 1 )); }
rm -f /tmp/claude/cache-month-202606.json
rm -rf "$TMPDIR_LBL"

TMPDIR_DEDUP=$(mktemp -d)
DEDUP_PROJ="$TMPDIR_DEDUP/.claude/projects"; mkdir -p "$DEDUP_PROJ/p"
cat > "$DEDUP_PROJ/p/s.jsonl" <<'EOF'
{"type":"assistant","message":{"id":"m1","usage":{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":100,"cache_read_input_tokens":200}}}
{"type":"assistant","message":{"id":"m1","usage":{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":100,"cache_read_input_tokens":200}}}
{"type":"assistant","message":{"id":"m1","usage":{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":100,"cache_read_input_tokens":200}}}
{"type":"assistant","message":{"id":"m2","usage":{"input_tokens":20,"output_tokens":8,"cache_creation_input_tokens":300,"cache_read_input_tokens":400}}}
EOF
DEDUP_CACHE="$TMPDIR_DEDUP/cache.json"; DEDUP_INDEX="$TMPDIR_DEDUP/index.json"
rebuild_all_sessions_index "$DEDUP_PROJ" "$DEDUP_CACHE" "$DEDUP_INDEX" || true
assert_eq "dedup by message.id: reads (m1 once + m2, not m1 x3)" "$(jq -r '.reads'   "$DEDUP_CACHE" 2>/dev/null)" "600"
assert_eq "dedup by message.id: writes (m1 once + m2)"          "$(jq -r '.writes'  "$DEDUP_CACHE" 2>/dev/null)" "400"
assert_eq "dedup by message.id: inputs (m1 once + m2)"          "$(jq -r '.inputs'  "$DEDUP_CACHE" 2>/dev/null)" "30"
assert_eq "dedup by message.id: outputs (m1 once + m2)"         "$(jq -r '.outputs' "$DEDUP_CACHE" 2>/dev/null)" "13"
rm -rf "$TMPDIR_DEDUP"

TMPDIR_FP=$(mktemp -d)
FP_PROJ="$TMPDIR_FP/.claude/projects"; mkdir -p "$FP_PROJ/p"
cat > "$FP_PROJ/p/s.jsonl" <<'EOF'
{"type":"assistant","message":{"usage":{"input_tokens":1,"output_tokens":2,"cache_creation_input_tokens":10,"cache_read_input_tokens":20}}}
{"type":"assistant","message":{"usage":{"input_tokens":1,"output_tokens":2,"cache_creation_input_tokens":10,"cache_read_input_tokens":20}}}
{"type":"user","message":{"content":"reset here"}}
{"type":"assistant","message":{"usage":{"input_tokens":1,"output_tokens":2,"cache_creation_input_tokens":10,"cache_read_input_tokens":20}}}
{"type":"assistant","message":{"usage":{"input_tokens":3,"output_tokens":4,"cache_creation_input_tokens":30,"cache_read_input_tokens":40}}}
{"type":"assistant","message":{"usage":{"input_tokens":3,"output_tokens":4,"cache_creation_input_tokens":30,"cache_read_input_tokens":40}}}
EOF
FP_CACHE="$TMPDIR_FP/cache.json"; FP_INDEX="$TMPDIR_FP/index.json"
rebuild_all_sessions_index "$FP_PROJ" "$FP_CACHE" "$FP_INDEX" || true
assert_eq "id-less fallback: reads (2xA + 1xB, dups skipped, reset across user row)"  "$(jq -r '.reads'   "$FP_CACHE" 2>/dev/null)" "80"
assert_eq "id-less fallback: writes"                                                  "$(jq -r '.writes'  "$FP_CACHE" 2>/dev/null)" "50"
assert_eq "id-less fallback: inputs"                                                  "$(jq -r '.inputs'  "$FP_CACHE" 2>/dev/null)" "5"
assert_eq "id-less fallback: outputs"                                                 "$(jq -r '.outputs' "$FP_CACHE" 2>/dev/null)" "8"
rm -rf "$TMPDIR_FP"

TMPDIR_NORM=$(mktemp -d)
NORM_PROJ="$TMPDIR_NORM/.claude/projects"; mkdir -p "$NORM_PROJ/p"
cat > "$NORM_PROJ/p/s.jsonl" <<'EOF'
{"type":"assistant","message":{"id":"norm1","usage":{"input_tokens":"abc","output_tokens":null,"cache_creation_input_tokens":-50,"cache_read_input_tokens":12.7}}}
EOF
NORM_CACHE="$TMPDIR_NORM/cache.json"; NORM_INDEX="$TMPDIR_NORM/index.json"
rebuild_all_sessions_index "$NORM_PROJ" "$NORM_CACHE" "$NORM_INDEX" || true
assert_eq "normalization: fractional 12.7 reads floors to 12" "$(jq -r '.reads'   "$NORM_CACHE" 2>/dev/null)" "12"
assert_eq "normalization: negative -50 writes clamps to 0"    "$(jq -r '.writes'  "$NORM_CACHE" 2>/dev/null)" "0"
assert_eq "normalization: non-number \"abc\" inputs -> 0"     "$(jq -r '.inputs'  "$NORM_CACHE" 2>/dev/null)" "0"
assert_eq "normalization: null outputs -> 0"                  "$(jq -r '.outputs' "$NORM_CACHE" 2>/dev/null)" "0"
rm -rf "$TMPDIR_NORM"

TMPDIR_V2=$(mktemp -d)
V2_PROJ="$TMPDIR_V2/.claude/projects"; mkdir -p "$V2_PROJ/pa" "$V2_PROJ/pb"
cat > "$V2_PROJ/pa/fileA.jsonl" <<'EOF'
{"type":"assistant","message":{"id":"va1","usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":100,"cache_read_input_tokens":111}}}
EOF
cat > "$V2_PROJ/pb/fileB.jsonl" <<'EOF'
{"type":"assistant","message":{"id":"vb1","usage":{"input_tokens":2,"output_tokens":2,"cache_creation_input_tokens":200,"cache_read_input_tokens":222}}}
EOF
V2_CACHE="$TMPDIR_V2/cache.json"; V2_INDEX="$TMPDIR_V2/index.json"
sleep 1
rebuild_all_sessions_index "$V2_PROJ" "$V2_CACHE" "$V2_INDEX" || true
assert_eq "v2 seed: fileA indexed at reads=111, v=2" \
    "$(jq -r 'to_entries[] | select(.key|endswith("fileA.jsonl")) | "\(.value.reads)/\(.value.v)"' "$V2_INDEX" 2>/dev/null)" "111/2"

jq 'to_entries | map(if (.key | endswith("fileB.jsonl")) then .value |= del(.v) else . end) | from_entries' \
    "$V2_INDEX" > "$V2_INDEX.tmp" && mv "$V2_INDEX.tmp" "$V2_INDEX"
sleep 1

FA_REF="$TMPDIR_V2/famref"; touch -r "$V2_PROJ/pa/fileA.jsonl" "$FA_REF"
echo '{"type":"assistant","message":{"id":"va2","usage":{"input_tokens":9,"output_tokens":9,"cache_creation_input_tokens":900,"cache_read_input_tokens":999}}}' > "$V2_PROJ/pa/fileA.jsonl"
touch -r "$FA_REF" "$V2_PROJ/pa/fileA.jsonl"

FB_REF="$TMPDIR_V2/fbref"; touch -r "$V2_PROJ/pb/fileB.jsonl" "$FB_REF"
echo '{"type":"assistant","message":{"id":"vb2","usage":{"input_tokens":8,"output_tokens":8,"cache_creation_input_tokens":800,"cache_read_input_tokens":888}}}' > "$V2_PROJ/pb/fileB.jsonl"
touch -r "$FB_REF" "$V2_PROJ/pb/fileB.jsonl"

rebuild_all_sessions_index "$V2_PROJ" "$V2_CACHE" "$V2_INDEX" || true
assert_eq "v2 entry carried forward UNTOUCHED (fileA reads stay 111, bytes on disk changed to 999 but ignored)" \
    "$(jq -r 'to_entries[] | select(.key|endswith("fileA.jsonl")) | .value.reads' "$V2_INDEX" 2>/dev/null)" "111"
assert_eq "stale/v-less entry RE-ENTERS recompute (fileB reads now 888, re-read despite unchanged mtime)" \
    "$(jq -r 'to_entries[] | select(.key|endswith("fileB.jsonl")) | .value.reads' "$V2_INDEX" 2>/dev/null)" "888"
assert_eq "re-entered entry stamped current v=2 on success" \
    "$(jq -r 'to_entries[] | select(.key|endswith("fileB.jsonl")) | .value.v' "$V2_INDEX" 2>/dev/null)" "2"
rm -rf "$TMPDIR_V2"

TMPDIR_FAIL=$(mktemp -d)
FAIL_PROJ="$TMPDIR_FAIL/.claude/projects"; mkdir -p "$FAIL_PROJ/p"
FAIL_FILE="$FAIL_PROJ/p/flaky.jsonl"
echo '{"type":"assistant","message":{"id":"good1","usage":{"input_tokens":5,"output_tokens":5,"cache_creation_input_tokens":50,"cache_read_input_tokens":100}}}' > "$FAIL_FILE"
FAIL_CACHE="$TMPDIR_FAIL/cache.json"; FAIL_INDEX="$TMPDIR_FAIL/index.json"
sleep 1
rebuild_all_sessions_index "$FAIL_PROJ" "$FAIL_CACHE" "$FAIL_INDEX" || true
assert_eq "pre-failure: good sums indexed (reads=100)" "$(jq -r '.reads' "$FAIL_CACHE" 2>/dev/null)" "100"

sleep 1
printf 'not json{{{\n' > "$FAIL_FILE"
rebuild_all_sessions_index "$FAIL_PROJ" "$FAIL_CACHE" "$FAIL_INDEX" || true
assert_eq "jq-failure sentinel: aggregate does NOT dip (still 100, not 0)" \
    "$(jq -r '.reads' "$FAIL_CACHE" 2>/dev/null)" "100"
assert_eq "jq-failure sentinel: attempts=1 after first failure" \
    "$(jq -r 'to_entries[] | select(.key|endswith("flaky.jsonl")) | .value.attempts' "$FAIL_INDEX" 2>/dev/null)" "1"
assert_eq "jq-failure sentinel: no current v (keeps retrying via the missing-set)" \
    "$(jq -r 'to_entries[] | select(.key|endswith("flaky.jsonl")) | .value.v' "$FAIL_INDEX" 2>/dev/null)" "null"

rebuild_all_sessions_index "$FAIL_PROJ" "$FAIL_CACHE" "$FAIL_INDEX" || true
assert_eq "jq-failure sentinel: attempts=2 (second consecutive failure)" \
    "$(jq -r 'to_entries[] | select(.key|endswith("flaky.jsonl")) | .value.attempts' "$FAIL_INDEX" 2>/dev/null)" "2"
assert_eq "jq-failure sentinel: still carries the old sums at attempts=2 (no dip)" \
    "$(jq -r '.reads' "$FAIL_CACHE" 2>/dev/null)" "100"

rebuild_all_sessions_index "$FAIL_PROJ" "$FAIL_CACHE" "$FAIL_INDEX" || true
assert_eq "jq-failure: 3rd consecutive failure parks v:-1" \
    "$(jq -r 'to_entries[] | select(.key|endswith("flaky.jsonl")) | .value.v' "$FAIL_INDEX" 2>/dev/null)" "-1"
assert_eq "jq-failure: parked entry excluded from pending" \
    "$(jq -r '.pending' "$FAIL_CACHE" 2>/dev/null)" "0"
rm -rf "$TMPDIR_FAIL"

TMPDIR_RESET=$(mktemp -d)
RESET_PROJ="$TMPDIR_RESET/.claude/projects"; mkdir -p "$RESET_PROJ/p"
RESET_FILE="$RESET_PROJ/p/flaky2.jsonl"
echo '{"type":"assistant","message":{"id":"r1","usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":10,"cache_read_input_tokens":20}}}' > "$RESET_FILE"
RESET_CACHE="$TMPDIR_RESET/cache.json"; RESET_INDEX="$TMPDIR_RESET/index.json"
sleep 1
rebuild_all_sessions_index "$RESET_PROJ" "$RESET_CACHE" "$RESET_INDEX" || true
sleep 1
printf 'not json{{{\n' > "$RESET_FILE"
rebuild_all_sessions_index "$RESET_PROJ" "$RESET_CACHE" "$RESET_INDEX" || true
assert_eq "reset-on-success setup: attempts=1 before recovery" \
    "$(jq -r 'to_entries[] | select(.key|endswith("flaky2.jsonl")) | .value.attempts' "$RESET_INDEX" 2>/dev/null)" "1"
sleep 1
echo '{"type":"assistant","message":{"id":"r2","usage":{"input_tokens":2,"output_tokens":2,"cache_creation_input_tokens":20,"cache_read_input_tokens":40}}}' > "$RESET_FILE"
rebuild_all_sessions_index "$RESET_PROJ" "$RESET_CACHE" "$RESET_INDEX" || true
assert_eq "reset-on-success: attempts cleared after a success" \
    "$(jq -r 'to_entries[] | select(.key|endswith("flaky2.jsonl")) | .value.attempts' "$RESET_INDEX" 2>/dev/null)" "null"
assert_eq "reset-on-success: v stamped current (2) on success" \
    "$(jq -r 'to_entries[] | select(.key|endswith("flaky2.jsonl")) | .value.v' "$RESET_INDEX" 2>/dev/null)" "2"
assert_eq "reset-on-success: sums reflect the NEW post-recovery content (40, not the old 20)" \
    "$(jq -r '.reads' "$RESET_CACHE" 2>/dev/null)" "40"
rm -rf "$TMPDIR_RESET"

CACHE_FUNCS_FILE=$(mktemp)
sed -n '/^_HUD_DEDUP_JQ=/,/^build_cache_lines "/{/^build_cache_lines "/!p;}' "$STATUSLINE" > "$CACHE_FUNCS_FILE"

TMPDIR_CKPT=$(mktemp -d)
CKPT_PROJ="$TMPDIR_CKPT/.claude/projects"; mkdir -p "$CKPT_PROJ"
for n in 1 2 3; do
    mkdir -p "$CKPT_PROJ/p$n"
    echo '{"type":"assistant","message":{"id":"ckid'"$n"'","usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":1,"cache_read_input_tokens":'"$((n*1000))"'}}}' > "$CKPT_PROJ/p$n/f.jsonl"
done
CKPT_CACHE="$TMPDIR_CKPT/cache.json"; CKPT_INDEX="$TMPDIR_CKPT/index.json"

SLOWJQ_DIR=$(mktemp -d)
REAL_JQ_BIN=$(command -v jq)
cat > "$SLOWJQ_DIR/jq" <<SLOWEOF
#!/usr/bin/env bash
sleep 0.5
exec "$REAL_JQ_BIN" "\$@"
SLOWEOF
chmod +x "$SLOWJQ_DIR/jq"

CKPT_TIMEOUT_BIN=""
for _cand in timeout gtimeout; do
    if command -v "$_cand" >/dev/null 2>&1; then CKPT_TIMEOUT_BIN="$_cand"; break; fi
done
if [ -z "$CKPT_TIMEOUT_BIN" ]; then
    echo "SKIP: checkpoint survives a kill -> neither timeout(1) nor gtimeout(1) available"
else
HIMMEL_STATUSLINE_CHECKPOINT_EVERY=1 PATH="$SLOWJQ_DIR:$PATH" \
    "$CKPT_TIMEOUT_BIN" --kill-after=3 -s TERM 7 bash -c '. "$1"; rebuild_all_sessions_index "$2" "$3" "$4"' _ \
    "$CACHE_FUNCS_FILE" "$CKPT_PROJ" "$CKPT_CACHE" "$CKPT_INDEX" >/dev/null 2>&1 || true
CKPT_KILLED_COUNT=$(jq -r 'length' "$CKPT_INDEX" 2>/dev/null) || CKPT_KILLED_COUNT=0
[ -n "$CKPT_KILLED_COUNT" ] || CKPT_KILLED_COUNT=0
CKPT_KILLED_READS=$(jq -r '.reads // 0' "$CKPT_CACHE" 2>/dev/null) || CKPT_KILLED_READS=0
[ -n "$CKPT_KILLED_READS" ] || CKPT_KILLED_READS=0
if [ "$CKPT_KILLED_COUNT" -gt 0 ] 2>/dev/null && [ "$CKPT_KILLED_COUNT" -le 3 ] 2>/dev/null; then
    if [ "$CKPT_KILLED_COUNT" -eq 3 ]; then
        echo "PASS: checkpoint survives a kill -> pass ran to completion, all 3 files persisted (reads=$CKPT_KILLED_READS)"; PASS=$(( PASS + 1 ))
    else
        echo "PASS: checkpoint survives a kill -> partial progress persisted ($CKPT_KILLED_COUNT/3 files, reads=$CKPT_KILLED_READS)"; PASS=$(( PASS + 1 ))
    fi
else
    echo "FAIL: checkpoint survives a kill -> expected 1-3 of 3 files persisted, got count='$CKPT_KILLED_COUNT'"; FAIL=$(( FAIL + 1 ))
fi
if [ "$CKPT_KILLED_READS" -gt 0 ] 2>/dev/null && [ "$CKPT_KILLED_READS" -le 6000 ] 2>/dev/null; then
    echo "PASS: checkpoint survives a kill -> totals persisted (reads=$CKPT_KILLED_READS, not the pre-checkpoint 0)"; PASS=$(( PASS + 1 ))
else
    echo "FAIL: checkpoint survives a kill -> reads should be in (0,6000], got $CKPT_KILLED_READS"; FAIL=$(( FAIL + 1 ))
fi
fi

rebuild_all_sessions_index "$CKPT_PROJ" "$CKPT_CACHE" "$CKPT_INDEX" || true
assert_eq "checkpoint heal: index has all 3 files after a follow-up pass" \
    "$(jq -r 'length' "$CKPT_INDEX" 2>/dev/null)" "3"
assert_eq "checkpoint heal: totals reach the full sum (1000+2000+3000)" \
    "$(jq -r '.reads' "$CKPT_CACHE" 2>/dev/null)" "6000"
assert_eq "checkpoint heal: pending reaches 0" \
    "$(jq -r '.pending' "$CKPT_CACHE" 2>/dev/null)" "0"
rm -rf "$TMPDIR_CKPT" "$SLOWJQ_DIR"

TMPDIR_PIN=$(mktemp -d)
PIN_PROJ="$TMPDIR_PIN/.claude/projects"; mkdir -p "$PIN_PROJ/proj-a"
echo '{"type":"assistant","message":{"id":"pinA1","usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":10,"cache_read_input_tokens":500}}}' > "$PIN_PROJ/proj-a/fileA.jsonl"
PIN_CACHE="$TMPDIR_PIN/cache.json"; PIN_INDEX="$TMPDIR_PIN/index.json"
rebuild_all_sessions_index "$PIN_PROJ" "$PIN_CACHE" "$PIN_INDEX" || true
assert_eq "mtime-pin setup: fileA seeded at reads=500" \
    "$(jq -r 'to_entries[] | select(.key|endswith("fileA.jsonl")) | .value.reads' "$PIN_INDEX" 2>/dev/null)" "500"

sleep 1
PIN_REF=$(mktemp)
sleep 1
echo '{"type":"assistant","message":{"id":"pinA2","usage":{"input_tokens":2,"output_tokens":2,"cache_creation_input_tokens":20,"cache_read_input_tokens":999}}}' > "$PIN_PROJ/proj-a/fileA.jsonl"

recomputed=""
tmp_old=$(mktemp); tmp_all=$(mktemp); tmp_rc=$(mktemp)
printf '%s' "$(cat "$PIN_INDEX")" > "$tmp_old"
printf '%s\n' "$PIN_PROJ/proj-a/fileA.jsonl" > "$tmp_all"
_hud_write_index_checkpoint "$PIN_CACHE" "$PIN_INDEX" "$PIN_REF"

PIN_IDX_MTIME=$(stat -c %Y "$PIN_INDEX" 2>/dev/null || stat -f %m "$PIN_INDEX" 2>/dev/null)
PIN_FILEA_MTIME=$(stat -c %Y "$PIN_PROJ/proj-a/fileA.jsonl" 2>/dev/null || stat -f %m "$PIN_PROJ/proj-a/fileA.jsonl" 2>/dev/null)
if [ "$PIN_IDX_MTIME" -lt "$PIN_FILEA_MTIME" ] 2>/dev/null; then
    echo "PASS: mtime pin -> checkpoint publish did NOT advance index mtime past fileA's mid-pass edit ($PIN_IDX_MTIME < $PIN_FILEA_MTIME)"; PASS=$(( PASS + 1 ))
else
    echo "FAIL: mtime pin -> index mtime ($PIN_IDX_MTIME) is not older than fileA's ($PIN_FILEA_MTIME); a later pass's -newer check would miss it forever"; FAIL=$(( FAIL + 1 ))
fi
assert_eq "mtime pin: fileA carried forward untouched by the mid-pass checkpoint (still 500)" \
    "$(jq -r 'to_entries[] | select(.key|endswith("fileA.jsonl")) | .value.reads' "$PIN_INDEX" 2>/dev/null)" "500"

rebuild_all_sessions_index "$PIN_PROJ" "$PIN_CACHE" "$PIN_INDEX" || true
assert_eq "mtime pin: NEXT pass re-scans fileA and picks up the NEW content (999, not still 500)" \
    "$(jq -r 'to_entries[] | select(.key|endswith("fileA.jsonl")) | .value.reads' "$PIN_INDEX" 2>/dev/null)" "999"
rm -f "$PIN_REF" "$tmp_old" "$tmp_all" "$tmp_rc" "$CACHE_FUNCS_FILE"
rm -rf "$TMPDIR_PIN"

TMPDIR_COLD=$(mktemp -d)
COLD_PROJ="$TMPDIR_COLD/.claude/projects"; mkdir -p "$COLD_PROJ"
for n in 1 2 3 4 5; do
    mkdir -p "$COLD_PROJ/p$n"
    echo '{"type":"assistant","message":{"id":"cold'"$n"'","usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":1,"cache_read_input_tokens":'"$((n*100))"'}}}' > "$COLD_PROJ/p$n/f.jsonl"
done
COLD_CACHE="$TMPDIR_COLD/cache.json"; COLD_INDEX="$TMPDIR_COLD/index.json"
HIMMEL_STATUSLINE_BACKFILL_MAX=2 rebuild_all_sessions_index "$COLD_PROJ" "$COLD_CACHE" "$COLD_INDEX" || true
assert_eq "cold start pass 1: bounded to BACKFILL_MAX (2 of 5 files), not all paths" \
    "$(jq -r 'length' "$COLD_INDEX" 2>/dev/null)" "2"
assert_eq "cold start pass 1: pending = 3 remaining unindexed files" \
    "$(jq -r '.pending' "$COLD_CACHE" 2>/dev/null)" "3"

HIMMEL_STATUSLINE_BACKFILL_MAX=2 rebuild_all_sessions_index "$COLD_PROJ" "$COLD_CACHE" "$COLD_INDEX" || true
assert_eq "cold start pass 2: another bounded slice (4 of 5 total)" \
    "$(jq -r 'length' "$COLD_INDEX" 2>/dev/null)" "4"
assert_eq "cold start pass 2: pending decreases monotonically (3 -> 1)" \
    "$(jq -r '.pending' "$COLD_CACHE" 2>/dev/null)" "1"

HIMMEL_STATUSLINE_BACKFILL_MAX=2 rebuild_all_sessions_index "$COLD_PROJ" "$COLD_CACHE" "$COLD_INDEX" || true
assert_eq "cold start pass 3: fully healed (5 of 5), never scanned all-at-once" \
    "$(jq -r 'length' "$COLD_INDEX" 2>/dev/null)" "5"
assert_eq "cold start pass 3: pending reaches 0" \
    "$(jq -r '.pending' "$COLD_CACHE" 2>/dev/null)" "0"
rm -rf "$TMPDIR_COLD"

TMPDIR_CRLF=$(mktemp -d)
CRLF_PROJ="$TMPDIR_CRLF/.claude/projects"; mkdir -p "$CRLF_PROJ/p"
CRLF_FILE="$CRLF_PROJ/p/f.jsonl"
echo '{"type":"assistant","message":{"id":"crlf1","usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":1,"cache_read_input_tokens":123}}}' > "$CRLF_FILE"
CRLF_CACHE="$TMPDIR_CRLF/cache.json"; CRLF_INDEX="$TMPDIR_CRLF/index.json"
sleep 1
rebuild_all_sessions_index "$CRLF_PROJ" "$CRLF_CACHE" "$CRLF_INDEX" || true
assert_eq "CRLF setup: file indexed at v=2, reads=123" "$(jq -r '.reads' "$CRLF_CACHE" 2>/dev/null)" "123"

CRLF_REF=$(mktemp); touch -r "$CRLF_FILE" "$CRLF_REF"
echo '{"type":"assistant","message":{"id":"crlf2","usage":{"input_tokens":9,"output_tokens":9,"cache_creation_input_tokens":9,"cache_read_input_tokens":999}}}' > "$CRLF_FILE"
touch -r "$CRLF_REF" "$CRLF_FILE"
rm -f "$CRLF_REF"

rebuild_all_sessions_index "$CRLF_PROJ" "$CRLF_CACHE" "$CRLF_INDEX" || true
assert_eq "CRLF: known v=2 path classified as NOT missing (sums stay 123, not needlessly re-scanned to 999)" \
    "$(jq -r '.reads' "$CRLF_CACHE" 2>/dev/null)" "123"
rm -rf "$TMPDIR_CRLF"

echo ""; echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
