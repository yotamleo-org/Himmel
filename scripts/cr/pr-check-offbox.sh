#!/usr/bin/env bash
# pr-check-offbox.sh — runs tests of one exact git tree on a test machine and judges the result on the station.
# Usage: pr-check-offbox.sh enabled | place | left-out | lint-at | tests-here | run --mode batch --base <sha> --head <sha> --list <file> --jobs <n> --out <new dir> [--cap SUITE_TIMEOUT|SUITE_RUN_BUDGET=<n>]... | run --mode all --order google|boat-google|boat --base <sha> --head <sha> --jobs-file <file, lines: shell|js|fast|commands|lint TAB name> [--main <sha>, which a lint job needs] --jobs <n> --js-jobs <n> --out <new dir> [--at-github <file, lines: a suite that GitHub runs instead>] [--cap SUITE_TIMEOUT=<n>] [--boat-secs <n>] [--google-hostkey "<type> <key>"] | judge --sent <dir> --answer <file> --out <new dir>
# Exit: 0 <out> holds one finished run on the head's tree, and <out>/verdicts, where a suite without a row has no verdict; 2 usage, or tests-here cannot tell; 3 the operator's setting is off; 75 no run counts and <out> is empty. With --mode all also 4 a fenced path, so nothing was sent; 76 like 75, and a place was only busy.
# shellcheck disable=SC2015
set -uo pipefail
BOAT_RUN_SECS=""
BOAT_LEFT_OUT_SECS=4200
BOAT_HOURS_STOP=60
LOG_BYTES_MOST=100000000
if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "pr-check-offbox.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

enabled() {
    local cfg="${HOME:-}/.himmel/config.json"
    [ -f "$cfg" ] && [ ! -L "$cfg" ] && [ "$(jq -r '.policy.PREPUBLISH_OFFBOX // empty' "$cfg")" = boat ]
}
setting_in() { [ -f "$1" ] && [ ! -L "$1" ] && jq -r --arg key "${2:-PREPUBLISH_OFFBOX}" '.policy[$key] // empty' "$1" 2>/dev/null; }
account_setting() { setting_in "$(node "${BASH_SOURCE[0]%/*}/../lib/policy-home.cjs" path)" "$@"; }
place() {
    local value
    value=$(setting_in "${HOME:-}/.himmel/config.json")
    case "$value" in
        boat) echo boat ;;
        google | boat-google) [ "$(account_setting)" != "$value" ] || printf '%s\n' "$value" ;;
    esac
}
left_out() {
    [ "$(setting_in "${HOME:-}/.himmel/config.json" PREPUBLISH_LEFT_OUT)" != boat ] || [ "$(account_setting PREPUBLISH_LEFT_OUT)" != boat ] || echo boat
}
lint_at() {
    local value
    value=$(setting_in "${HOME:-}/.himmel/config.json" PREPUBLISH_LINT_AT)
    [[ ! "$value" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || [ "$(account_setting PREPUBLISH_LINT_AT)" != "$value" ] || printf '%s\n' "$value"
}
policy_tests_here() {
    local at said value
    for at in "$1" "$1/.himmel" "$1/.himmel/config.json"; do
        if [ -L "$at" ] && [ ! -e "$at" ]; then die "$at is a link that leads nowhere"; fi
        said=$(env LC_ALL=C ls -d -- "$at" 2>&1) && continue
        case "$said" in "ls: "*": No such file or directory") return 0 ;; *) die "$at cannot be read" ;; esac
    done
    value=$(jq -rs 'if length == 1 and (.[0] | type) == "object" then .[0].policy else error("no settings") end
        | if . == null then "" elif type != "object" then error("no settings")
          elif has("PREPUBLISH_TESTS_HERE") then .PREPUBLISH_TESTS_HERE | if . == "on" or . == "off" then . else "other" end
          else "" end' "$at" 2>/dev/null) || die "$at cannot be read as settings"
    case "$value" in "" | on) ;; off) echo off ;; *) die "PREPUBLISH_TESTS_HERE in $at is neither on nor off" ;; esac
}
tests_here() {
    local uid user home used own=""
    uid=$(/usr/bin/id -u) || die "the system does not name this account"
    user=$(/usr/bin/id -un) || [ "$user" = "$uid" ] || die "the system does not name this account"
    used=$(policy_tests_here "${HOME:-}") || exit 2
    if [ "$user" != "$uid" ]; then
        [[ "$user" =~ ^[A-Za-z_][A-Za-z0-9_.-]*$ ]] && eval "home=~$user" && [[ "$home" = /* ]] || die "the system names no home for this account"
        own=$(policy_tests_here "$home") || exit 2
    fi
    [ -z "$used$own" ] || echo off
}
case "$*" in
    place) place; exit 0 ;;
    left-out) left_out; exit 0 ;;
    lint-at) lint_at; exit 0 ;;
    tests-here | "run --mode all "* | "judge "*) ;;
    *) enabled || exit 3 ;;
esac

die() { echo "pr-check-offbox: $*" >&2; exit 2; }
verb=${1:-}
[ "$#" = 0 ] || shift
case "$verb" in
    enabled) [ "$#" = 0 ] || die "enabled takes no arguments"; exit 0 ;;
    tests-here) tests_here; exit 0 ;;
    run | judge) ;;
    *) die "usage: pr-check-offbox.sh enabled | run --mode batch --base <sha> --head <sha> --list <file> --jobs <n> --out <new dir> [--cap NAME=VALUE]..." ;;
esac
mode="" base="" head="" main="" list="" jobs="" out="" caps="" order="" jobs_file="" at_github="" js_jobs="" sent="" answer="" hostkey=()
while [ "$#" -gt 0 ]; do
    [ "$#" -ge 2 ] || die "$1 needs a value, or is unknown"
    case "$1" in
        --mode) case "$2" in batch | all) ;; *) die "unknown mode $2" ;; esac; mode=$2 ;;
        --order) case "$2" in google | boat-google | boat) ;; *) die "unknown order $2" ;; esac; order=$2 ;;
        --jobs-file) jobs_file=$2 ;;
        --at-github) [ -f "$2" ] || die "--at-github takes a file"; at_github=$2 ;;
        --js-jobs) [[ "$2" =~ ^[1-9][0-9]?$ ]] || die "--js-jobs takes a number from 1 to 99"; js_jobs=$2 ;;
        --boat-secs) [[ "$2" =~ ^[1-9][0-9]{2,3}$ ]] && [ "$2" -gt 200 ] && [ "$2" -le 4200 ] || die "--boat-secs takes a number from 201 to 4200"; BOAT_RUN_SECS=$2 BOAT_LEFT_OUT_SECS=$2 ;;
        --google-hostkey) hostkey=(--google-hostkey "$2") ;;
        --sent) sent=$2 ;;
        --answer) answer=$2 ;;
        --base) base=$2 ;;
        --head) head=$2 ;;
        --main) [[ "$2" =~ ^[0-9a-f]{40}$ ]] || die "--main takes a full commit id"; main=$2 ;;
        --list) list=$2 ;;
        --jobs) [[ "$2" =~ ^[1-9][0-9]?$ ]] || die "--jobs takes a number from 1 to 99"; jobs=$2 ;;
        --out) out=$2 ;;
        --cap) [[ "$2" =~ ^(SUITE_TIMEOUT|SUITE_RUN_BUDGET)=[1-9][0-9]{0,5}$ ]] || die "unknown cap $2"; caps="$caps$2"$'\n' ;;
        *) die "unknown option $1" ;;
    esac
    shift 2
done
case "$verb:$mode" in
    judge:) mode=judge; [ -f "$sent/jobs" ] && [ -f "$sent/meta" ] && [ -f "$answer" ] && [ -n "$out" ] || die "judge needs --sent, --answer and --out" ;;
    judge:*) die "judge takes no --mode" ;;
    run:all) [ -n "$order" ] && [ -f "$jobs_file" ] && [ -n "$jobs" ] && [ -n "$js_jobs" ] && [ -n "$out" ] || die "run --mode all needs --order, --base, --head, --jobs-file, --jobs, --js-jobs and --out" ;;
    *) [ -n "$mode" ] && [ -n "$jobs" ] && [ -f "$list" ] && [ -n "$out" ] || die "run needs --mode, --base, --head, --list, --jobs and --out" ;;
esac
[ "$mode" != batch ] || enabled || exit 3
[ "$mode:$order" != all:boat ] || [ "$(left_out)" = boat ] || { echo "pr-check-offbox: the order boat needs the setting PREPUBLISH_LEFT_OUT, and it is off" >&2; exit 3; }
[ "$mode" = judge ] || [[ "$base $head" =~ ^[0-9a-f]{40}\ [0-9a-f]{40}$ ]] || die "--base and --head take full commit ids"
case "${HIMMEL_REPO:-}" in /*) ;; *) die "use an absolute HIMMEL_REPO" ;; esac
. "$HIMMEL_REPO/scripts/lib/git-clean.sh" || exit 2
. "$HIMMEL_REPO/scripts/lib/prim.sh" || exit 2
. "$HIMMEL_REPO/scripts/vm/boat/lib/boat-fence.sh" || exit 2
git_env_scrub
export GIT_NO_REPLACE_OBJECTS=1 LC_ALL=C
home=""
if [ "$mode" = batch ]; then
    common=$(git rev-parse --path-format=absolute --git-common-dir) || exit 2
    tmp=$(tmpdir) || die "no scratch directory"
else
    user=$(/usr/bin/id -un) && [[ "$user" =~ ^[A-Za-z_][A-Za-z0-9_.-]*$ ]] && eval "home=~$user" && [ -d "$home" ] || die "the system names no home for this account"
    [ "$mode" = judge ] || common=$(git rev-parse --path-format=absolute --git-common-dir) || exit 2
    tmp=$(umask 077 && mkdir -p "$home/.himmel/state" && TMPDIR="$home/.himmel/state" tmpdir) || die "no scratch directory"
fi
mkdir "$tmp/payload" && mkfifo "$tmp/tick" && : >"$tmp/list" && : >"$tmp/verdicts" && : >"$tmp/stderr" || exit 2
mkdir "$out" || { rm -rf "$tmp"; die "--out must be a new directory"; }

tree="" reason=interrupted refusal=75 pool_pid="" place="" machine="" address="" about="" last="" unsaved="" begun=""
plain() { tr -cd '[:print:]' | cut -c1-600; }
pool_said() { sed -n "s/^$1-pool: //p" "$tmp/stderr" | awk 'over || /^(started|reused|leased|starting instabox|the watcher stays|cannot claim the pool)/ { next } /^instabox refused: / { second = $0; next } /^provider=instabox .*exit=125$/ { $0 = "instabox " $0 } /^provider=/ { next } /^instabox / { over = 1 } { last = $0 } /^start refused: / { exit } END { print (last == "" ? second : last) }' | plain; }
instabox_said() {
    local said
    said=$(sed -n 's/^boat-pool: //p' "$tmp/stderr" | awk '/^instabox refused: / { sub(/^instabox refused: /, ""); said = $0 } /^instabox (start unclear|copy failed)/ { sub(/^instabox /, ""); said = $0; over = 1 } /^provider=instabox .*exit=125$/ && !over { said = "the run ended with exit 125" } END { print said }' | plain)
    case "$said" in
        "unpublished change to guard or trust files" | "vm.places keeps unpublished commits off InstaBox") said="$said; use the Mac, or ask again after the push" ;;
        "barred ticket" | "unknown ticket or internal change" | "shared guard policy or barred list denied the change"*) said="$said; use the Mac" ;;
    esac
    printf '%s' "$said"
}
audit() {
    local file="$common/offbox-runs.jsonl" lease line
    lease=$(sed -n 's/^boat-pool: \(started\|reused\) \([A-Za-z0-9_-]*\) .*/\1 \2/p' "$tmp/stderr" | tail -n 1)
    line=$(jq -cn --arg time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg mode "$mode" --arg head "$head" --arg tree "$tree" --arg lease "$lease" \
        --arg place "$place" --arg machine "$machine" --arg address "$address" --argjson seconds "$SECONDS" --arg outcome "$reason" --rawfile list "$tmp/list" --rawfile verdicts "$tmp/verdicts" '
        ($verdicts | split("\n") | map(select(. != "") | split("\t"))) as $v
        | ($lease | split(" ")) as $l
        | {time: $time, mode: $mode, head: $head, tree: $tree, sandbox: ($l[1] // null), start: ({started: "new", reused: "reused"}[$l[0] // ""]),
           seconds: $seconds, outcome: $outcome,
           passed: [$v[] | select(.[1] == "pass") | .[0]], red: [$v[] | select(.[1] == "red") | .[0]],
           none: (($list | split("\n") | map(select(. != ""))) - [$v[] | select(.[1] != "cut") | .[0]])}
        + if $mode == "all" then {place: $place, machine: $machine} else {} end
        + if $address != "" then {address: $address} else {} end') &&
        [ ! -L "$file" ] && printf '%s\n' "$line" >>"$file" || echo "pr-check-offbox: cannot write the audit line to $file" >&2
}
# shellcheck disable=SC2329
on_exit() {
    local rc=$?
    trap - EXIT INT TERM
    [ -z "$pool_pid" ] || kill -TERM "$pool_pid" 2>/dev/null
    if [ -n "$unsaved" ]; then
        for _ in 1 2 3 4 5; do [ -n "$pool_pid" ] && kill -0 "$pool_pid" 2>/dev/null || break; sleep 1; done
        read_machine
        [ -z "$machine" ] || keep_raw
    fi
    if [ "$rc" != 0 ]; then
        rm -rf "${out:?}"/*
        : >"$tmp/verdicts"
    fi
    [ "$mode" = judge ] || audit
    rm -rf "$tmp"
    exit "$rc"
}
trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
refuse() {
    reason=$(printf '%s' "$*" | plain)
    printf 'OFFBOX none: %s\n' "$reason" >&2
    exit "$refusal"
}
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d ' ' -f 1; }
decode() { jq -rj --arg k "$1" 'if .type == $k then .data elif has($k) then .[$k] else empty end' "$tmp/stdout" 2>/dev/null; }

why="" second="" to="" log="" log_rc=125 log_why="" cut=false
unpack() { base64 --decode 2>/dev/null | gzip -dc 2>/dev/null | head -c "$((LOG_BYTES_MOST + 1))" >"$tmp/raw" && [ "$(wc -c <"$tmp/raw")" -le "$LOG_BYTES_MOST" ]; }
row() { printf '%s\t%s\t%s\t%s\t%s\n' "$@"; }
sent_value() { sed -n "s/^$1=//p" "$sent/meta"; }
answer_counts() {
    jq -e 'def text: type == "string"; (.nonce | text) and (.before | text) and (.after | text) and (.cut | type) == "boolean" and (.changed | type) == "array"
        and (.files | type) == "object" and (.jobs | type) == "array" and all(.jobs[]; (.kind | text) and (.name | text) and (.log | text))' "$answer" >/dev/null 2>&1 ||
        { why="the result is malformed"; return 1; }
    [ "$(jq -r .nonce "$answer")" = "$(sent_value nonce)" ] || { why="the result belongs to another run"; return 1; }
}
read_log() {
    local kind=$1 name=$2
    log="$to/logs/$(printf '%s' "$name" | tr '/' '_').log" log_rc=125 log_why=""
    : >"$log"
    case "$(jq --arg kind "$kind" --arg name "$name" '[.jobs[] | select(.kind == $kind and .name == $name)] | length' "$answer")" in
        0) log_why="no log"; return ;;
        1) ;;
        *) log_why="twice"; return ;;
    esac
    jq -j --arg kind "$kind" --arg name "$name" '.jobs[] | select(.kind == $kind and .name == $name) | .log' "$answer" | unpack || log_why="not readable"
    if [ "$(wc -c <"$tmp/raw")" -gt "$LOG_BYTES_MOST" ]; then
        log_why="cut off"
        echo "pr-check-offbox: the log of $name is larger than $LOG_BYTES_MOST bytes, so it counts as cut off" >&2
    fi
    [ -z "$log_why" ] || return
    log_why=$(awk -v nonce="$(sent_value nonce)" -v head="$(sent_value head)" -v kind="$kind" -v name="$name" '
        { last = $0 }
        NR == 1 { first = $0 }
        index($0, "OFFBOX-LOG " nonce " ") == 1 { starts++ }
        index($0, "OFFBOX-END " nonce " ") == 1 { ends++ }
        END {
            split(first, f, " ")
            if (f[1] == "OFFBOX-LOG" && f[3] != head) print "another head"
            else if (f[1] != "OFFBOX-LOG" || f[2] != nonce) print "cut off"
            else if (first != "OFFBOX-LOG " nonce " " head " " kind " " name) print "not readable"
            else if (starts > 1 || ends > 1) print "twice"
            else if (split(last, l, " ") != 3 || l[1] != "OFFBOX-END" || l[2] != nonce || l[3] !~ /^[0-9]+$/) print "cut off"
            else print "ends with " l[3]
        }' "$tmp/raw") || log_why="not readable"
    sed '1d' "$tmp/raw" >"$log"
    case "$log_why" in
        "ends with "*)
            [ -z "$(tail -c 1 "$tmp/raw")" ] || { log_why="cut off"; return; }
            log_rc=${log_why#ends with } log_why=""
            sed '1d;$d' "$tmp/raw" >"$log" ;;
    esac
}
bad_log() {
    case "$cut:$log_why" in
        "true:no log" | "true:cut off") row "$1" cut - - "not finished before the limit" ;;
        *) row "$1" red 125 - "$log_why" ;;
    esac
}
file_of_run() {
    case "$(jq -r --arg k "$1" '.files[$k] | type' "$answer")" in
        string) jq -j --arg k "$1" '.files[$k]' "$answer" | unpack && atomic_write "$2" <"$tmp/raw" && [ -z "$(tail -c 1 "$2")" ] ;;
        null) : >"$2" ;;
        *) return 1 ;;
    esac
}
judge_shell() {
    local kind=$1 name=$2 prefix=$3 whole="" partial="" suite
    read_log "$kind" "$name"
    if [ "$cut:$log_why" = "true:cut off" ] && [ "$(head -n 1 "$tmp/raw")" = "OFFBOX-LOG $(sent_value nonce) $(sent_value head) $kind $name" ]; then
        partial=1
    elif [ -n "$log_why" ]; then
        while IFS= read -r suite; do bad_log "$suite"; done <"$tmp/$kind"
        return
    fi
    : >"$to/${prefix}manifest" && : >"$to/${prefix}skip-passes.txt" && file_of_run "${prefix}manifest" "$to/${prefix}manifest" && file_of_run "${prefix}skips" "$to/${prefix}skip-passes.txt" || whole="the list of finished suites is not readable"
    awk -v code="$log_rc" -v whole="$whole" -v partial="${partial:+OFFBOX-OVER $(sent_value nonce)}" '
        function name(p) { sub(/ .*/, "", p); sub(/^\.\//, "", p); return p }
        FILENAME == ARGV[1] { order[++total] = $0; next }
        FILENAME == ARGV[2] { split($0, f, "\t"); if (f[1] == "skip") may[f[2]] = f[3]; next }
        FILENAME == ARGV[3] { sub(/^\.\//, ""); if (!($0 in part)) parts++; part[$0]; next }
        FILENAME == ARGV[4] {
            if ($1 == "ran") { rows[name($3)]++; ran[name($3)] = $2 }
            else if ($1 == "skip" || $1 == "unrun" || $1 == "notfound") { rows[name($2)]++; state[name($2)] = $1 }
            next
        }
        partial != "" && $0 == partial { exit }
        /^== Summary ==$/ { summaries++ }
        summaries && /^ PASS: [0-9]+$/ { counts++; want = $2 }
        summaries && /^ skipped=[0-9]+ / { skip_counts++; want_parts = substr($1, 9) }
        /^\[PASS\] / { got++ }
        {
            if (match($0, /^\[[^]]*\] +/)) tag = substr($0, 2, index($0, "]") - 2)
            else if (match($0, /^CAP-[A-Z]+ /)) tag = substr($0, 1, RLENGTH - 1)
            else next
            rest = substr($0, RLENGTH + 1)
            suite = name(rest)
            if (tag == "PASS" && rest ~ /^[^ ]+ \([0-9]+s\)$/) { pass[suite]++; seconds[suite] = rest }
            else if (tag == "FAIL") {
                fail[suite]++
                if (rest ~ /^[^ ]+ \(rc=[0-9]+, [0-9]+s\)$/) { seconds[suite] = rest; rc[suite] = rest; sub(/.*\(rc=/, "", rc[suite]); sub(/,.*/, "", rc[suite]) }
            }
            else if (tag == "SKIP") { skip[suite]++; sub(/^[^ ]+ +(— +)?/, "", rest); said[suite] = rest }
            else if (tag == "FLAKE") flake[suite]++
            else if (tag == "QUARANTINE" || tag ~ /^CAP[ -]/) note[suite] = "the runner says " tag
        }
        END {
            if (partial != "") code = 0
            if (whole == "" && code != 0 && code != 1) whole = "the runner ended with exit " code
            if (whole == "" && partial == "" && (summaries != 1 || counts != 1 || skip_counts != 1)) whole = "the log has no single whole summary"
            if (whole == "" && partial == "" && got + 0 != want + 0) whole = "the log has " got + 0 " pass lines, its summary says " want
            if (whole == "" && partial == "" && parts + 0 != want_parts + 0) whole = "the skip list has " parts + 0 " suites, the summary says " want_parts
            for (i = 1; i <= total; i++) if (fail[order[i]] || flake[order[i]] || order[i] in note || state[order[i]] == "unrun") told = 1
            if (whole == "" && code == 1 && got && !told) whole = "the runner ended with exit 1, and no suite line says why"
            for (i = 1; i <= total; i++) {
                s = order[i]
                sub(/.*[ (]/, "", seconds[s]); sub(/s\)$/, "", seconds[s])
                if (seconds[s] == "") seconds[s] = "-"
                verdict = "red"; number = 125; reason = ""
                if (whole != "") reason = whole
                else if (fail[s]) { if (rc[s] + 0 > 0) number = rc[s] }
                else if (flake[s]) reason = "it passed only at the second try"
                else if (pass[s] == 1 && !skip[s] && rows[s] == 1 && ran[s] == "0") { verdict = "pass"; number = 0; if (s in part) reason = "skipped cases" }
                else if (pass[s]) reason = "the log and the list of finished suites disagree"
                else if (skip[s] == 1 && state[s] == "skip" && s in may && said[s] == may[s]) { verdict = "skip"; number = 0; reason = may[s] }
                else if (skip[s]) reason = "it was skipped there: " said[s]
                else if (s in note) reason = note[s]
                else if (partial != "" && s in ran && ran[s] != "0" && ran[s] != "137") number = ran[s]
                else if (partial != "" || state[s] == "unrun") { verdict = "cut"; number = "-"; reason = "not finished before the limit" }
                else reason = "no line of the log names it"
                printf "%s\t%s\t%s\t%s\t%s\n", s, verdict, number, seconds[s], reason
            }
        }
    ' "$tmp/$kind" "$HIMMEL_REPO/scripts/ci/suite-reasons.tsv" "$to/${prefix}skip-passes.txt" "$to/${prefix}manifest" "$log"
}
judge_js() {
    local name=$1 sign=$2 found
    read_log js "$name"
    if [ -n "$log_why" ]; then bad_log "$name"; return; fi
    if [ "$log_rc" != 0 ]; then row "$name" red "$log_rc" - ""; return; fi
    if [ "$sign" = sh ]; then row "$name" pass 0 - ""; return; fi
    found=$(awk -v sign="$sign" -v own="/$name" '
        function ends(path) { return path != "" && substr($0, length($0) - length(path) + 1) == path }
        BEGIN {
            # Match the Node build command in impacted-suites.sh.
            if (index(own, "/marketplace/plugins/luna-mcp/tests/") == 1 && own ~ /[.]test[.]ts$/) {
                built = own
                sub("/tests/", "/dist/tests/", built)
                sub(/[.]ts$/, ".js", built)
            }
        }
        { gsub(/\033\[[0-9;]*m/, "") }
        /^(ℹ|#) fail [1-9]/ || /^ *[1-9][0-9]* fail$/ || (/^ *Tests +/ && /[1-9][0-9]* failed/) { failed = 1 }
        /^(ℹ|#) skipped [1-9]/ || /^ *[1-9][0-9]* skip$/ || (/^ *Tests +/ && /[1-9][0-9]* skipped/) { skipped = 1 }
        sign == "node" && index($0, "OFFBOX-NODE ended ") == 1 && (ends(own) || ends(built)) { ended++ }
        sign == "bun" && /^Ran [1-9][0-9]* tests? across 1 file[.]/ { ended++ }
        sign == "vitest" && /^ *Tests +/ && /[1-9][0-9]* passed/ {
            sum = 0
            n = split($0, word, /[ |()]+/)
            for (i = 1; i < n; i++) if (word[i] ~ /^[0-9]+$/ && word[i + 1] ~ /^[a-z]/) sum += word[i]
            if (match($0, /\([0-9]+\) *$/) && substr($0, RSTART + 1) + 0 == sum) ended = 1; else short = 1
        }
        END { print failed ? "failed" : (sign != "script" && ended != 1 || short) ? "early" : skipped ? "skipped" : "good" }
    ' "$log")
    case "$found" in
        good) row "$name" pass 0 - "" ;;
        skipped) row "$name" pass 0 - "skipped cases" ;;
        failed) row "$name" red 125 - "exit 0, but a summary line counts a failure" ;;
        *) row "$name" red 125 - "stopped early" ;;
    esac
}
unpack_fast() {
    local tag name data file form='^(roots|record|P[123]/(list|header|manifest|canary[.]status|canary[.]log|fail-logs/[A-Za-z0-9._-]+))$'
    while read -r tag name data; do
        [ "$tag" = OFFBOX-FAST ] || continue
        file="$to/fast/$name"
        [[ "$name" =~ $form ]] && [ ! -e "$file" ] && mkdir -p "${file%/*}" && printf '%s' "$data" | unpack && atomic_write "$file" <"$tmp/raw" || return 1
    done <"$log"
    [ -f "$to/fast/roots" ]
}
judge_other() {
    read_log "$1" "$2"
    if [ -n "$log_why" ]; then bad_log "$2"; return; fi
    if [ "$1" = fast ] && ! unpack_fast; then
        rm -rf "${to:?}/fast"
        log_why="not readable"
        bad_log "$2"
    elif [ "$log_rc" != 0 ]; then row "$2" red "$log_rc" - ""
    elif [ "$1" = fast ] && ! grep -qE $'^status\t(complete|partial)$' "$to/fast/record"; then row "$2" red 125 - "exit 0, but its record is not complete or partial"
    elif [ "$1" = commands ] && grep -q '^FAIL ' "$log"; then row "$2" red 125 - "exit 0, but the log has a FAIL line"
    elif [ "$1" = commands ] && [ "$(grep -cE '^OK documented commands: [1-9][0-9]* rows' "$log")" != 1 ]; then row "$2" red 125 - "stopped early"
    elif [ "$1" = lint ] && ! grep -q '^PASS ' "$log"; then row "$2" red 125 - "stopped early"
    else row "$2" pass 0 - ""
    fi
}
replay_answer() {
    local file
    jq -e '(.replay | type) == "object" and (.replay.answer | type) == "string" and (.replay.error | type) == "string" and (.replay.files | type) == "object" and all(.replay.files[]; type == "string")' "$answer" >/dev/null 2>&1 ||
        { why="the replay sent no result"; return 1; }
    jq -j .replay.answer "$answer" | unpack && cp "$tmp/raw" "$tmp/replay.json" || { why="the answer of the replay is not readable"; return 1; }
    [ -s "$tmp/replay.json" ] || { why="the replay has no answer: $(jq -r .replay.error "$answer" | plain)"; return 1; }
    jq -e --arg head "$(sent_value commit)" --arg base "$(sent_value base)" '.v == 1 and .head == $head and .base == $base and (.models | type) == "array" and (.models | length) > 0 and
        all(.models[]; (.id | type) == "string" and (.id | test("^[A-Za-z0-9][A-Za-z0-9._-]*$")) and (.verdict | type) == "string")' "$tmp/replay.json" >/dev/null 2>&1 ||
        { why="the answer of the replay is malformed or for another version"; return 1; }
    jq -e --slurpfile said "$tmp/replay.json" '[$said[0].models[].id] as $ids | all(.replay.files | keys[];
        (contains("\n") | not) and test("^[A-Za-z0-9][A-Za-z0-9._-]*/(bundle[.]json|[0-9]+-[A-Za-z0-9._-]+)$") and (split("/")[0] | IN($ids[])))' "$answer" >/dev/null 2>&1 ||
        { why="the answer of the replay names a file outside its folder"; return 1; }
    mkdir "$to/replay" || { why="cannot write the answer of the replay"; return 1; }
    jq -r '.replay.files | keys[]' "$answer" >"$tmp/replay.names" || { why="cannot read the files of the replay"; return 1; }
    while IFS= read -r file; do
        mkdir -p "$to/replay/${file%/*}" && jq -j --arg f "$file" '.replay.files[$f]' "$answer" | unpack && atomic_write "$to/replay/$file" <"$tmp/raw" ||
            { why="a file of the replay is not readable"; return 1; }
    done <"$tmp/replay.names"
    jq -c --arg anchor "${anchor:-}" '.anchor = $anchor' "$tmp/replay.json" >"$tmp/replay.stamped" &&
        atomic_write "$to/replay.json" <"$tmp/replay.stamped" || { why="cannot write the answer of the replay"; return 1; }
}
judge_replay() {
    local why=""
    if replay_answer; then row "$1" pass 0 - ""
    else
        rm -rf "${to:?}/replay" "${to:?}/replay.json"
        row "$1" red 125 - "$why"
    fi
}
judge_answer() {
    local kind name sign moved=""
    to=$1
    answer_counts || return 1
    cut=$(jq -r .cut "$answer")
    mkdir "$to/logs" && awk -F '\t' '$1 == "shell" { print $2 }' "$sent/jobs" >"$tmp/shell" && awk -F '\t' '$1 == "daily" { print $2 }' "$sent/jobs" >"$tmp/daily" || { why="cannot write the verdicts"; return 1; }
    if [ "$(jq -r '.before + " " + .after' "$answer")" != "$(sent_value tree) $(sent_value tree)" ]; then
        moved="the checkout there was not the head's tree: $(jq -r '.changed | map(tostring) | join(" ")' "$answer" | plain)"
    fi
    {
        [ ! -s "$tmp/shell" ] || judge_shell shell batch ""
        [ ! -s "$tmp/daily" ] || judge_shell daily daily daily-
        while IFS=$'\t' read -r kind name sign; do
            case "$kind" in
                js) judge_js "$name" "$sign" ;;
                fast | commands | lint) judge_other "$kind" "$name" ;;
                replay) judge_replay "$name" ;;
            esac
        done <"$sent/jobs"
    } | awk -F '\t' -v OFS='\t' -v moved="$moved" 'moved != "" { $2 = "red"; $3 = 125; $5 = moved } { print }' >"$to/verdicts" || { why="cannot judge the result"; return 1; }
    [ "$(cut -f 1 "$to/verdicts" | sort)" = "$(cut -f 2 "$sent/jobs" | sort)" ] || { why="cannot judge the result"; return 1; }
}
if [ "$mode" = judge ]; then
    judge_answer "$out" || refuse "$why"
    exit 0
fi

[ "$mode" != batch ] || [ -z "${HIMMEL_BOAT_TEST+x}" ] || refuse "HIMMEL_BOAT_TEST is set, so the pool would run the caller's CLI"
tree=$(git rev-parse --verify --quiet "$head^{tree}") || refuse "cannot read the head's tree"

git -c diff.relative=false diff --name-only --no-renames -z "$base" "$head" >"$tmp/diff" || refuse "cannot list the changed files"
: >"$tmp/changed"
while IFS= read -r -d '' path; do
    if secret_path "$path"; then
        [ "$mode" = batch ] || refusal=4
        refuse "the diff holds the fenced path $(printf '%q' "$path")"
    fi
    printf '%s\n' "$path" >>"$tmp/changed" || refuse "cannot list the changed files"
done <"$tmp/diff" || refuse "cannot read the changed files"
[ -z "$path" ] || refuse "the list of changed files is cut off"

if [ "$mode" = batch ]; then
    awk -F '\t' '
        FILENAME == ARGV[1] { touched[$0]; next }
        FILENAME == ARGV[2] {
            if ($1 != "offbox") next
            row[$2]
            n = split($3, file, " ")
            for (i = 1; i <= n; i++) if (file[i] in touched) home[$2]
            next
        }
        ($0 in row) && !($0 in home) && !($0 in touched) && !sent[$0]++
    ' "$tmp/changed" "$HIMMEL_REPO/scripts/ci/suite-reasons.tsv" "$list" >"$tmp/list" || refuse "cannot read the offbox rows"
    [ -s "$tmp/list" ] || refuse "no suite may leave the station for this head"
else
    cut -f 2 "$jobs_file" >"$tmp/list" || refuse "cannot read the jobs"
    [ -s "$jobs_file" ] && [ -z "$(tail -c 1 "$jobs_file")" ] && ! grep -qvE $'^((shell|js|fast|commands|lint)\t[A-Za-z0-9._/@+-]+|replay\tmodel-replay)$' "$jobs_file" && [ -z "$(sort "$jobs_file" | uniq -d)" ] || refuse "the jobs are malformed"
    [ -n "$main" ] || ! grep -q $'^lint\t' "$jobs_file" || refuse "the lint job needs --main"
    ! grep -q $'^replay\t' "$jobs_file" || [ "$order" = boat ] || refuse "the replay job goes only to Boat, so nothing is sent"
fi

declare -F recorded_session >/dev/null || refuse "cannot check for recorded sessions"
git -c diff.relative=false diff --name-only --no-renames --diff-filter=d -z "$base" "$head" >"$tmp/to-send" || refuse "cannot list the files to send"
while IFS= read -r -d '' path; do
    if ! git cat-file blob "$head:$path" >"$tmp/blob" || recorded_session "$path" "$tmp/blob"; then
        [ "$mode" = batch ] || refusal=4
        refuse "remove $(printf '%q' "$path") from the change before sending it: recorded session or unreadable file"
    fi
done <"$tmp/to-send" || refuse "cannot check the files to send"
[ -z "$path" ] || refuse "the list of files to send is cut off"

for_google=(/usr/bin/env -i "HOME=$home" "PATH=/usr/local/bin:/usr/bin:/bin" LANG=C)
for_boat=(/usr/bin/env -i "HOME=$home" "PATH=/usr/local/bin:/usr/bin:/bin:$home/.local/bin:/opt/homebrew/bin" LANG=C ${GUARD_CHANGE:+"GUARD_CHANGE=$GUARD_CHANGE"})
copy_in_use() {
    local changed loose
    anchor=$(git -C "$HIMMEL_REPO" rev-parse --verify --quiet 'HEAD^{commit}') || refuse "the commit of the himmel copy in use cannot be read"
    [ -n "$(git -C "$HIMMEL_REPO" for-each-ref --contains "$anchor" --format='%(refname)' refs/remotes/origin)" ] || refuse "the commit ${anchor:0:12} of the himmel copy in use is not public -> in $HIMMEL_REPO switch to a commit that is on GitHub"
    changed=$(git -C "$HIMMEL_REPO" --no-optional-locks status --porcelain --untracked-files=no) &&
        loose=$(git -C "$HIMMEL_REPO" ls-files --others --exclude-standard -- scripts/cr scripts/ci scripts/lib scripts/hooks scripts/testing scripts/vm) || refuse "the files of the himmel copy in use cannot be compared"
    [ -z "$changed" ] || refuse "the himmel copy in use has changed or staged files: $(printf '%s\n' "$changed" | awk '!more && NR <= 5 && length(s) + length($0) < 300 { s = s (s == "" ? "" : ", ") $0; next } { more++ } END { print s (!more ? "" : s == "" ? more " with long names" : " and " more " more") }') -> in $HIMMEL_REPO run git restore --staged . (it deletes no file), then git stash if a file is still changed"
    [ -z "$loose" ] || refuse "the himmel copy in use has loose program files, first $(printf '%s\n' "$loose" | awk 'NR == 1') -> move them out of $HIMMEL_REPO"
}
never_boat() {
    local numbers texts
    if ! numbers=$("${for_google[@]}" /bin/bash "$HIMMEL_REPO/scripts/vm/google/google-pool.sh" never-boat </dev/null 2>"$tmp/never-boat") || ! [[ "$numbers" =~ ^[0-9]+($'\n'[0-9]+)*$ ]]; then
        numbers=$(sed -n 's/^google-pool: //p' "$tmp/never-boat" | tail -n 1 | plain)
        no_boat="Boat is closed: ${numbers:-the never-to-Boat list cannot be read}"
        return
    fi
    no_boat="this change may not go to Boat: its ticket can't be told"
    [ "$(git rev-parse --verify --quiet HEAD)" = "$head" ] && texts=$(git symbolic-ref --quiet --short HEAD && git -c log.showSignature=false log --format=%s "$base..$head" --) || return
    grep -qiE '(^|[^[:alnum:]])himmel-[0-9]+' <<<"$texts" || return
    printf '%s\n' "${texts//[!0-9]/$'\n'}" | sed 's/^0*\([0-9]\)/\1/' >"$tmp/numbers" && numbers=$(printf '%s\n' "$numbers" | sed 's/^0*\([0-9]\)/\1/') || return
    grep -qxF -e "$numbers" "$tmp/numbers"
    case "$?" in
        0) no_boat="this change may not go to Boat" ;;
        1) no_boat="" ;;
    esac
}
no_boat=""
if [ "$mode" = all ]; then
    [[ "$caps" != *SUITE_RUN_BUDGET* ]] || die "--mode all takes only the cap SUITE_TIMEOUT"
    [ "$order" != boat ] || BOAT_RUN_SECS=$BOAT_LEFT_OUT_SECS
    [ "$order" = google ] || [ -n "$BOAT_RUN_SECS" ] || refuse "boat-google can't be used yet: Boat's time isn't measured"
    copy_in_use
    never_boat
fi

url=$(git config --get remote.origin.url) || refuse "remote.origin.url is not set"
case "$url" in
    git@github.com:*) url="https://github.com/${url#git@github.com:}" ;;
    ssh://git@github.com/*) url="https://github.com/${url#ssh://git@github.com/}" ;;
esac
[[ "$url" =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || refuse "remote.origin.url is not a plain github.com URL"

copies="$common/offbox-copies"
[ ! -L "$copies" ] && (umask 077 && mkdir -p "$copies") &&
    atomic_write "$copies/copy-$head-${tmp##*/}" <"$tmp/to-send" || refuse "cannot save the list of files to send"
find "$copies/." ! -name . -type d -prune -o -type f -name 'copy-*-prim.??????' -mtime +14 -exec rm -f {} + ||
    refuse "cannot retire old copy lists"

commit=$(GIT_AUTHOR_NAME=offbox GIT_AUTHOR_EMAIL=offbox@localhost GIT_AUTHOR_DATE='@0 +0000' \
    GIT_COMMITTER_NAME=offbox GIT_COMMITTER_EMAIL=offbox@localhost GIT_COMMITTER_DATE='@0 +0000' \
    git commit-tree "$tree" -p "$base" -m offbox </dev/null) || refuse "cannot make the commit to send"
printf '%s\n^%s\n' "$commit" "$base" | git pack-objects --revs --thin --stdout -q >"$tmp/payload/tree.pack" || refuse "cannot pack the head's tree"

pin() { sed -n "s/^ *$2=\"\{0,1\}\([A-Za-z0-9.]*\)\"\{0,1\}\$/\1/p" "$1" | awk 'NR == 1'; }
pin_rows() {
    local pins="$HIMMEL_REPO/scripts/machine-setup/installer-pins.sh" go_v uv_v claude_v node_v node_sum bun_v bun_sum shfmt_v shfmt_sum check_v check_sums ruff_v ruff_sums wheel=py2.py3-none-manylinux1_x86_64.manylinux2014_x86_64.manylinux_2_17_x86_64.manylinux_2_5_x86_64.whl
    node_v=$(pin "$pins" NODE_VERSION)
    node_sum=$(pin "$pins" NODE_TARBALL_SHA256)
    go_v=$(pin "$pins" GO_VERSION)
    uv_v=$(pin "$pins" UV_VERSION)
    claude_v=$(pin "$pins" CLAUDE_VERSION)
    bun_v=$(pin "$HIMMEL_REPO/scripts/station-ops/gcp-worker.sh" BUN_VERSION)
    bun_sum=$(pin "$HIMMEL_REPO/scripts/station-ops/gcp-worker.sh" BUN_SHA256)
    shfmt_v=$(pin "$HIMMEL_REPO/.github/workflows/ci.yml" shfmt_ver)
    shfmt_sum=$(pin "$HIMMEL_REPO/.github/workflows/ci.yml" shfmt_sha)
    check_v=$(sed -n 's/^shellcheck-py==\([0-9.]*\).*/\1/p' "$HIMMEL_REPO/.github/ci-image/requirements-shellcheck.txt")
    check_sums=$(sed -n 's/^ *--hash=sha256:\([0-9a-f]*\).*/\1/p' "$HIMMEL_REPO/.github/ci-image/requirements-shellcheck.txt" | paste -sd, -)
    ruff_v=$(sed -n 's/^ruff==\([0-9.]*\).*/\1/p' "$HIMMEL_REPO/.github/ci-image/requirements-ruff.txt")
    ruff_sums=$(sed -n 's/^ *--hash=sha256:\([0-9a-f]*\).*/\1/p' "$HIMMEL_REPO/.github/ci-image/requirements-ruff.txt" | paste -sd, -)
    printf '%s\t%s\t%s\t%s\n' \
        node "$node_v" "https://nodejs.org/dist/v$node_v/node-v$node_v-linux-x64.tar.xz" "$node_sum" \
        bun "$bun_v" "https://github.com/oven-sh/bun/releases/download/bun-v$bun_v/bun-linux-x64.zip" "$bun_sum" \
        shfmt "$shfmt_v" "https://github.com/mvdan/sh/releases/download/v$shfmt_v/shfmt_v${shfmt_v}_linux_amd64" "$shfmt_sum" \
        shellcheck "$check_v" "https://files.pythonhosted.org/packages/py2.py3/s/shellcheck-py/shellcheck_py-$check_v-$wheel" "$check_sums" \
        ruff "$ruff_v" "https://files.pythonhosted.org/packages/py3/r/ruff/ruff-$ruff_v-py3-none-manylinux2014_x86_64.manylinux_2_17_x86_64.whl" "$ruff_sums" \
        go "$go_v" "https://go.dev/dl/go$go_v.linux-amd64.tar.gz" "$(pin "$pins" GO_LINUX_X64_SHA256)" \
        uv "$uv_v" "https://github.com/astral-sh/uv/releases/download/$uv_v/uv-x86_64-unknown-linux-gnu.tar.gz" "$(pin "$pins" UV_SHA256)" \
        'claude' "$claude_v" "https://downloads.claude.ai/claude-code-releases/$claude_v/linux-x64/claude" "$(pin "$pins" CLAUDE_LINUX_X64_SHA256)"
}
pin_rows >"$tmp/payload/pins" &&
    [ "$(grep -cE $'^[a-z]+\t[0-9][0-9.]*\thttps://[^\t]+\t[0-9a-f]{64}(,[0-9a-f]{64})*$' "$tmp/payload/pins")" = 8 ] || refuse "cannot read the tool pins"

python_rows() {
    local requirements="$HIMMEL_REPO/.github/ci-image/requirements-ci.txt" name file version sums wheel tag
    for wheel in pre-commit:py2.py3 cfgv:py2.py3 identify:py2.py3 distlib:py2.py3 virtualenv:py3 nodeenv:py3 filelock:py3 platformdirs:py3 python-discovery:py3 packaging:py3; do
        name=${wheel%:*} tag=${wheel#*:}
        version=$(awk -v want="$name==" 'index($1, want) == 1 { print substr($1, length(want) + 1) }' "$requirements") &&
            sums=$(awk -v want="$name==" '/^[^ #]/ { on = index($1, want) == 1 } on && sub(/.*--hash=sha256:/, "") { print $1 }' "$requirements" | paste -sd, -) || return
        file=${name//-/_}
        printf '%s\t%s\thttps://files.pythonhosted.org/packages/%s/%s/%s/%s-%s-%s-none-any.whl\t%s\n' \
            "${name//-/}" "$version" "$tag" "${name:0:1}" "$file" "$file" "$version" "$tag" "$sums"
    done
}
more_pins() {
    local dockerfile="$HIMMEL_REPO/.github/ci-image/Dockerfile" jq_v gitleaks_v
    python_rows || return
    jq_v=$(pin "$dockerfile" 'ARG JQ_VERSION')
    gitleaks_v=$(pin "$dockerfile" 'ARG GITLEAKS_VERSION')
    printf '%s\t%s\t%s\t%s\n' \
        jq "$jq_v" "https://github.com/jqlang/jq/releases/download/jq-$jq_v/jq-linux-amd64" "$(pin "$dockerfile" 'ARG JQ_SHA256')" \
        gitleaks "$gitleaks_v" "https://github.com/gitleaks/gitleaks/releases/download/v$gitleaks_v/gitleaks_${gitleaks_v}_linux_x64.tar.gz" "$(pin "$dockerfile" 'ARG GITLEAKS_SHA256')"
}
package_rows() {
    case "$1" in
    24.04) printf '%s\t%s\t%s\n' \
        bison '2:3.8.2+dfsg-1ubuntu0.24.04.1' 9d75084d1293f68f3c1a2ee677dea5baa4e010bac2d4c455d8e23177e97aa353 \
        expect 5.45.4-3 c674010c394cbd3a40fe0635fd4a660c95c5faf5bda29b74d15be3866a1d93f3 \
        tcl-expect 5.45.4-3 622bac80cc9e896dcef94f191103cb1ce36ff7ce6e819ca8e3d31716cb2085b8 \
        fish 3.7.0-1 da21699b9750e8d90b7306192267e72900c1d51c1849b4fa1a680363a8d50cde \
        fish-common 3.7.0-1 38fdb2f1a820e65b93d6ef99063e8d070998eb70c34e2ddacf35294ddbf935a4 \
        zsh 5.9-6ubuntu2 bd5cc8dd3a01a6db38c0a815d75202c356a9c7f378674ba7bed9bc86dcba8af0 \
        zsh-common 5.9-6ubuntu2 56d160585b417af0cc04d7372f74a3b734609d7cc43ef8ea6e92bfdfc27f77c3 \
        python3 3.12.3 - ;;
    26.04) printf '%s\t%s\t%s\n' \
        bison '2:3.8.2+dfsg-1ubuntu0.26.04.1' df3c66f15d5736094da21d45506c81027091c5a28f7b8f358bbef616a261a530 \
        expect 5.45.4-4build1 c1c8e4be558d2f23d4daf09d94d71183f618c9cba912691973fbb7f155181014 \
        tcl-expect 5.45.4-4build1 8c6df60c5904091854350aa0f1c1c4e33a87da6fd4f356a407bbcdeef49abfed \
        fish 4.2.1-3.2 548bff3c10daf951e0b4b356a258f0fed49cf98443575a7fb0e9ed976600ad13 \
        fish-common 4.2.1-3.2 6048d375aa4928f43f954fb178bdae6acfed3d01c614ac2c40d0a44af28bd518 \
        zsh 5.9-8ubuntu3 f863e8039e5a5c02a24424f9a6af81f8129187cff9283864152d0091d0cc0c10 \
        zsh-common 5.9-8ubuntu3 91eeb8ea91acb7fe46b252eb7ff44888906edaaaba4c3c46b06f503b1a5704f2 \
        python3 3.14.3 - ;;
    esac
}
sign_of() {
    case "$1" in
        *.sh) echo sh; return ;;
        *.test.*) ;;
        test-*.mjs | test-*.js | */test-*.mjs | */test-*.js)
            if [ -f "$1" ] && ! grep -q -- "[\"']\(node\|bun\):test[\"']" "$1"; then echo script; return; fi ;;
    esac
    case "$(bash "$HIMMEL_REPO/scripts/cr/impacted-suites.sh" --runner "$1")" in
        *vitest\ run*) echo vitest ;;
        *bun\ test*) echo bun ;;
        "") if [ -f "$1" ] && grep -q "[\"']bun:test[\"']" "$1"; then echo bun; else echo node; fi ;;
        *) echo node ;;
    esac
}
replay_pins() {
    local tlc
    tlc=$(jq -r '.tlc.version + " " + .tlc.sha256' "$HIMMEL_REPO/scripts/qa/model-registry.json") || return 1
    printf '%s\t%s\t%s\t%s\n' \
        java 21.0.13.1 "https://github.com/adoptium/temurin21-binaries/releases/download/jdk-21.0.13.1%2B2/OpenJDK21U-jre_x64_linux_hotspot_21.0.13.1_2.tar.gz" 18f44fab9065217f3ba61d0eef8a7b5f3c3713aa7293001b0d4ac10ede3850f0 \
        tlc "${tlc% *}" "https://github.com/tlaplus/tlaplus/releases/download/v${tlc% *}/tla2tools.jar" "${tlc#* }"
}
replay_why=""
replay_files() {
    local file said
    said=$(node "$HIMMEL_REPO/scripts/qa/qa-model-replay.mjs" inputs --base "$base" --head "$head" --out "$tmp/models" 2>&1 </dev/null) ||
        { replay_why=$(printf '%s' "$said" | sed -n '$s/^qa-model-replay[.]mjs: //;$p' | plain); return 1; }
    find "$tmp/models" -type f -print0 >"$tmp/models.list" || { replay_why="the model files cannot be listed"; return 1; }
    while IFS= read -r -d '' file; do
        said=$(bash "$HIMMEL_REPO/scripts/handover/chief-kit/bucket-gitleaks.sh" --config "$HIMMEL_REPO/.gitleaks.toml" "$file" </dev/null) ||
            { replay_why=$(printf '%s: %s' "${file#"$tmp/models/"}" "$said" | plain); return 1; }
    done <"$tmp/models.list"
    tar -C "$tmp/models" -cf "$tmp/payload/models.tar" . || { replay_why="the model files cannot be packed"; return 1; }
}
write_payload() {
    local kind name pins=20
    more_pins >>"$tmp/payload/pins" || refuse "cannot read the tool pins"
    git show "$head:scripts/ci/suite-tiers.tsv" 2>/dev/null | awk -F '\t' '!/^#/ && $2 == "daily" { print $1 }' >"$tmp/tier-daily"
    while IFS=$'\t' read -r kind name; do
        [ "$kind" != shell ] || ! grep -qxF -- "$name" "$tmp/tier-daily" || kind=daily
        if [ "$kind" = js ]; then printf '%s\t%s\t%s\n' "$kind" "$name" "$(sign_of "$name")"; else printf '%s\t%s\n' "$kind" "$name"; fi
    done <"$jobs_file" >"$tmp/payload/jobs" &&
        package_rows 24.04 >"$tmp/payload/packages-24.04" &&
        package_rows 26.04 >"$tmp/payload/packages-26.04" &&
        printf '%s=%s\n' mode setup url "$url" base "$base" commit "$commit" anchor "$anchor" main "${main:-$anchor}" >"$tmp/payload/setup" &&
        cp "$HIMMEL_REPO/scripts/cr/pr-check-offbox.guest.sh" "$tmp/payload/guest.sh" &&
        cp "$HIMMEL_REPO/scripts/cr/pr-check-offbox-keeper.sh" "$tmp/payload/keeper.sh" &&
        cp "$HIMMEL_REPO/scripts/lib/prim.sh" "$tmp/payload/prim.sh" &&
        cp "$HIMMEL_REPO/scripts/cr/pr-check-offbox-checkout.sh" "$tmp/payload/checkout.sh" || refuse "cannot write the payload"
    if [ -n "$at_github" ]; then
        ! grep -qvE '^[A-Za-z0-9._/@+-]+[.]sh$' "$at_github" && cp "$at_github" "$tmp/payload/at-github" || refuse "the list of the suites left to GitHub holds something other than paths of suites"
    fi
    if [ -n "${SUITE_PARALLEL_DENY:-}" ]; then
        [ -f "$SUITE_PARALLEL_DENY" ] && cp "$SUITE_PARALLEL_DENY" "$tmp/deny" || refuse "cannot read the list of SUITE_PARALLEL_DENY"
        awk '$1 == "" || $1 ~ /^#/ { next } $1 !~ /^[A-Za-z0-9._*\/-]*\/[A-Za-z0-9._*-]+[.]sh$/ { exit 1 } { print $1 }' "$tmp/deny" >"$tmp/payload/deny" ||
            refuse "the list of SUITE_PARALLEL_DENY holds something other than paths of suites"
    fi
    if grep -q $'^replay\t' "$tmp/payload/jobs"; then
        if replay_files; then
            replay_pins >>"$tmp/payload/pins" || refuse "cannot read the tool pins"
            pins=22
        else
            awk -F '\t' '$1 != "replay"' "$tmp/payload/jobs" >"$tmp/jobs-kept" && cp "$tmp/jobs-kept" "$tmp/payload/jobs" || refuse "cannot write the payload"
            [ -s "$tmp/payload/jobs" ] || refuse "$replay_why"
        fi
    fi
    [ "$(grep -cE $'^[a-z]+\t[0-9][0-9.]*\thttps://[^\t]+\t[0-9a-f]{64}(,[0-9a-f]{64})*$' "$tmp/payload/pins")" = "$pins" ] || refuse "cannot read the tool pins"
    mkdir "$out/sent" && cp "$tmp/payload/jobs" "$out/sent/jobs" || refuse "cannot write the result"
    sent="$out/sent"
}
rest() { read -r -t 1 <>"$tmp/tick" || :; }
relay() {
    local part="" alive=1 line
    while [ "$alive" = 1 ]; do
        kill -0 "$pool_pid" 2>/dev/null || alive=0
        while IFS= read -r line || { part=$part$line && false; }; do
            line=$part$line part=""
            case "$line" in "google-pool: "* | "boat-pool: "*) printf '%s\n' "$(printf '%s' "$line" | plain 7<&-)" >&2 ;; esac
        done <&7
        [ "$alive" = 0 ] || rest
    done 7<"$tmp/stderr"
}
boat_open() {
    local left
    left=$("${for_boat[@]}" /bin/bash "$HIMMEL_REPO/scripts/vm/boat/boat-pool.sh" status --json --pool prepublish-google </dev/null 2>/dev/null |
        jq -r '.remote.vm_hours_remaining | select(type == "number") | . * 100 | floor' 2>/dev/null) || left=""
    [[ "$left" =~ ^-?[0-9]+$ ]] || { why="the hours left in Boat's plan cannot be read"; return 1; }
    [ "$left" -gt "$((BOAT_HOURS_STOP * 100))" ] || { why="Boat's plan has $((left / 100)) hours left, and the last check stops at $BOAT_HOURS_STOP"; return 1; }
}
take_answer() {
    local found
    if [ "$place" = boat ]; then decode stdout >"$tmp/plain" || { why="the output is not readable"; return 1; }; else cp "$tmp/stdout" "$tmp/plain"; fi
    found=$(grep -c '^OFFBOX1 ' "$tmp/plain")
    [ "$found" = 1 ] || { why="it printed $found result lines, not one"; return 1; }
    [ -z "$(tail -c 1 "$tmp/plain")" ] && awk '/^OFFBOX1 / { printf "%s", $3; exit NF != 3 }' "$tmp/plain" >"$tmp/frame" || { why="its result line is cut off"; return 1; }
    [ "$(sha256 <"$tmp/frame")" = "$(awk '/^OFFBOX1 / { print $2 }' "$tmp/plain")" ] || { why="the result does not match its SHA-256"; return 1; }
    answer="$out/answer"
    base64 --decode <"$tmp/frame" >"$answer" 2>/dev/null || { why="the result is malformed"; return 1; }
    answer_counts
}
answer_lines() { if jq -e . "$tmp/stdout" >/dev/null 2>&1; then jq -c . "$tmp/stdout"; else cat "$tmp/stdout"; fi; }
last_line() {
    {
        decode stdout
        echo
        answer_lines | jq -Rr '(fromjson? // null) as $it | if ($it | type) == "object" then $it | if (.error // .message) or has("stdout") or has("stderr") or has("exitCode") or .type == "stdout" or .type == "stderr" or .type == "exit" then empty else tojson end
            elif test("^\\s*[{]\\s*\"((stdout|stderr|exitCode)\"\\s*:|type\"\\s*:\\s*\"(stdout|stderr|exit)\")") then empty else . end'
        grep -vE '^(google-pool: leased|boat-pool: (started|reused|provider=|starting instabox|the watcher stays|cannot claim the pool)) ?' "$tmp/stderr"
        decode stderr
        echo
        answer_lines | jq -Rr 'select(test("^\\s*[{]\\s*\"((error|message)\"\\s*:|type\"\\s*:\\s*\"error\")") and (fromjson? // null) == null)'
        answer_lines | jq -Rr 'fromjson? | objects | select(.error // .message) | del(.stdout, .stderr, .data) | tojson'
    } | grep -v '^OFFBOX1 ' | grep '[^[:space:]]' | tail -n 1 | plain
}
clip() {
    local size
    size=$(wc -c <"$1") || return 1
    if [ "$size" -gt 10000000 ]; then
        head -c 5000000 "$1" && printf '\n[%s bytes are left out here]\n' "$((size - 10000000))" && tail -c 5000000 "$1"
    else
        head -c 10000000 "$1"
    fi
}
read_machine() {
    machine=$(sed -n -e 's/^google-pool: leased //p' -e 's/^boat-pool: started \([A-Za-z0-9_-]*\) .*/\1/p' -e 's/^boat-pool: reused \([A-Za-z0-9_-]*\) .*/\1/p' "$tmp/stderr" | tail -n 1)
    case "$place:$machine" in google:*" "*) address=${machine#* } machine=${machine%% *} ;; esac
}
keep_raw() {
    local lost="$home/.himmel/state/offbox-lost" id=${machine//[!A-Za-z0-9_-]/_} name line at part n old form='^[0-9]{8}T[0-9]{6}Z-[A-Za-z0-9_-]{1,60}-[0-9]+$'
    local -a kept=()
    id=${id:0:60}
    name="$unsaved-$id-$$"
    part="$lost/.$name"
    about="its output could not be kept"
    if [ ! -L "$lost" ] && (umask 077 && mkdir -p "$lost") 2>/dev/null && [ -n "$(find "$lost" -maxdepth 0 -type d ! -perm -020 ! -perm -002)" ]; then
        [ "$begun" = "$name" ] || [ -e "$lost/$name" ] || [ -L "$lost/$name" ] || [ -e "$part" ] || [ -L "$part" ] || begun=$name
        if [ "$begun" = "$name" ]; then
            [ -d "$lost/$name" ] || { { [ -d "$part" ] || mkdir -m 700 "$part"; } && clip "$tmp/stdout" >"$part/stdout" && clip "$tmp/stderr" >"$part/stderr" && touch "$part" && mv "$part" "$lost/$name"; } 2>/dev/null
            if [ -d "$lost/$name" ]; then
                about="its output is kept in ~/.himmel/state/offbox-lost/$name"
                for at in "$lost"/*; do
                    [[ -d "$at" && ! -L "$at" && "$at" != "$lost/$name" && "${at##*/}" =~ $form ]] && kept+=("$at")
                done
                while [ "${#kept[@]}" -gt 19 ]; do
                    old=0
                    for n in "${!kept[@]}"; do [ ! "${kept[n]}" -ot "${kept[old]}" ] || old=$n; done
                    rm -rf "${kept[old]}"
                    unset "kept[old]"
                    kept=("${kept[@]}")
                done
                for at in "$lost"/.[0-9]*; do
                    [[ ! -L "$at" && -d "$at" && "${at##*/.}" =~ $form ]] && ! kill -0 "${at##*-}" 2>/dev/null && rm -rf "$at"
                done
            else
                rm -rf "${part:?}"
            fi
        fi
    fi
    printf 'OFFBOX the run on %s has no result, %s\n' "$id" "$about" >&2
    unsaved=""
    line=$(last_line)
    last="${line:+its last line: }${line:-no line of it says why}"
}
ask() {
    local until=$2 secs=4200 budget=3000 rc said busy='^admission refused: (active-cap|remote-window-minute|remote-window-hour)(; idle .* is kept)?$'
    local spent='^admission refused: (local-day-budget|remote-window-day|included-starts-used)(; idle .* is kept)?$' limit off="" closed="" insta
    local -a pool
    place=$1 why="" second=""
    if [ "$place" = boat ]; then
        secs=${BOAT_RUN_SECS:-4200}
        boat_open || { ! grep -q $'^replay\t' "$jobs_file" && "${for_boat[@]}" /bin/bash "$HIMMEL_REPO/scripts/lib/vm-places.sh" list </dev/null 2>/dev/null | grep -x instabox >/dev/null && off=--no-boat closed=$why; } || return 1
        pool=("${for_boat[@]}" /bin/bash "$HIMMEL_REPO/scripts/vm/boat/boat-pool.sh" run --billed --pool prepublish-google --max-sandboxes 100 --max-starts-per-day place --type default ${off:+"$off"})
        ! grep -q $'^replay\t' "$jobs_file" || pool+=(--boat-only)
    else
        pool=("${for_google[@]}" /bin/bash "$HIMMEL_REPO/scripts/vm/google/google-pool.sh" run ${hostkey[@]+"${hostkey[@]}"})
    fi
    [ ! -f "$tmp/payload/models.tar" ] || budget=1980
    nonce=$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n') && [ "${#nonce}" = 32 ] &&
        printf '%s=%s\n' nonce "$nonce" head "$head" tree "$tree" base "$base" commit "$commit" place "$place" jobs "$jobs" js_jobs "$js_jobs" limit "$((secs - 200))" budget "$budget" >"$tmp/payload/meta" &&
        printf '%s' "$caps" >>"$tmp/payload/meta" && cp "$tmp/payload/meta" "$sent/meta" || refuse "cannot write the payload"
    while :; do
        : >"$tmp/stdout" && : >"$tmp/stderr" || refuse "cannot write the output"
        begun=""
        unsaved=$(date -u +%Y%m%dT%H%M%SZ)
        "${pool[@]}" --timeout "$secs" --wait-secs "$((until > SECONDS ? until - SECONDS : 0))" --payload "$tmp/payload" -- bash keeper.sh </dev/null >"$tmp/stdout" 2>"$tmp/stderr" &
        pool_pid=$!
        relay
        wait "$pool_pid"
        rc=$?
        pool_pid=""
        said=$(pool_said "$place")
        address="" about="" last=""
        read_machine
        [ "$place" != boat ] || { insta=$(instabox_said) second=${insta:-$second}; }
        [[ "$place:$rc" = boat:125 && ( "$said" =~ $busy || "$said" =~ $spent ) ]] || break
        [ -z "$machine" ] || keep_raw
        if [ "$SECONDS" -ge "$until" ]; then
            [[ "$said" =~ $spent ]] || { why="only busy"; return 2; }
            case "${BASH_REMATCH[1]}" in
                local-day-budget) limit="startsPerDay of the Boat entry in vm.places" ;;
                remote-window-day) limit="the share of the Boat account's day window (on paid100 set in ~/.himmel/vm/boat-limits.json)" ;;
                *) limit="the included starts of the Boat plan" ;;
            esac
            why="$said, the limit is $limit${about:+, $about}"
            return 1
        fi
        sleep "$((until - SECONDS < 60 ? until - SECONDS : 60))"
    done
    ! take_answer || { unsaved=""; return 0; }
    [ -z "$machine" ] || keep_raw
    unsaved=""
    case "$place:$rc:$said" in
        *:0:* | *:91:*) why="$why${about:+, $about, $last}"; return 1 ;;
        "google:75:every machine of Google is busy" | "boat:125:every sandbox is busy and the pool is full") why="only busy"; return 2 ;;
        google:125:* | boat:125:* | boat:2:*) ;;
        google:*) said=$(sed -n 's/^offbox-guest: //p' "$tmp/stderr" | tail -n 1 | plain) ;;
        boat:*) said=$(decode stderr | sed -n 's/^offbox-guest: //p' | tail -n 1 | plain) ;;
    esac
    case "$said" in
        "instabox "*)
            why=${closed:-$(sed -n -e 's/^boat-pool: \(admission refused: .*\)/\1/p' -e 's/^boat-pool: \(boat refused: .*\)/\1/p' "$tmp/stderr" | tail -n 1 | plain)}
            case "$machine" in instabox-*) second="$second${about:+, $about}" ;; *) why="$why${about:+${why:+, }$about}" ;; esac
            return 1 ;;
    esac
    why="${said:-the run ended with exit $rc}${about:+, $about}"
    [ -n "$said" ] || why="$why${last:+, $last}"
    return 1
}
if [ "$mode" = all ]; then
    write_payload
    until_secs=1200 told=""
    case "$order" in google) places="google boat" ;; boat) places=boat until_secs=0 ;; *) places="boat google" ;; esac
    if [ -n "$no_boat" ]; then
        printf 'OFFBOX not run at boat: %s\n' "$no_boat" >&2
        places=${places//boat/} until_secs=2400
    fi
    for next in $places; do
        if [ "$SECONDS" -gt 2400 ]; then
            told="$told; too little time is left for $next"
            break
        fi
        rc=0
        ask "$next" "$until_secs" || rc=$?
        [ "$rc" != 0 ] || break
        [[ "$why" != "start refused: "* ]] || refuse "$why${second:+; instabox: $second}"
        [ "$rc" != 2 ] || refusal=76
        why="${why:+$next: $why}${second:+${why:+; }instabox: $second}"
        printf 'OFFBOX not run at %s\n' "$why" >&2
        told="${told:+$told; }$why" place="" machine="" address=""
        until_secs=2400
    done
    [ -n "$place" ] || refuse "no result from a test machine ($told${no_boat:+${told:+; }boat: $no_boat})"
    refusal=75
    printf '%s\n' "$place" >"$out/place" && judge_answer "$out" && { [ -z "$replay_why" ] || row model-replay red 125 - "$replay_why" >>"$out/verdicts"; } &&
        cp "$out/verdicts" "$tmp/verdicts" || refuse "${why:-cannot write the verdicts}"
    reason=finished
    exit 0
fi

nonce=$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')
[ "${#nonce}" = 32 ] || refuse "cannot make a nonce"
printf '%s=%s\n' mode "$mode" url "$url" base "$base" commit "$commit" tree "$tree" nonce "$nonce" jobs "$jobs" >"$tmp/payload/meta" &&
    printf '%s' "$caps" >>"$tmp/payload/meta" &&
    cp "$tmp/list" "$tmp/payload/list" &&
    cp "$HIMMEL_REPO/scripts/cr/pr-check-offbox.guest.sh" "$tmp/payload/guest.sh" || refuse "cannot write the payload"

bash "$HIMMEL_REPO/scripts/vm/boat/boat-pool.sh" run --billed --pool prepublish --type default --timeout 3600 --wait-secs 120 \
    --payload "$tmp/payload" -- bash guest.sh </dev/null >"$tmp/stdout" 2>"$tmp/stderr" &
pool_pid=$!
wait "$pool_pid"
rc=$?
pool_pid=""

if [ "$rc" != 0 ]; then
    said=$(decode stderr | sed -n 's/^offbox-guest: //p' | tail -n 1)
    case "$rc" in 2 | 125) said=$(pool_said boat) ;; esac
    case "$rc:$said" in
        *:) refuse "the sandbox run ended with exit $rc" ;;
        2:* | 125:*) refuse "$said" ;;
        *) refuse "the sandbox run ended with exit $rc: $said" ;;
    esac
fi

decode stdout >"$tmp/plain" || refuse "the sandbox's output is not readable"
found=$(grep -c '^OFFBOX1 ' "$tmp/plain")
[ "$found" = 1 ] || refuse "the sandbox printed $found result lines, not one"
[ -z "$(tail -c 1 "$tmp/plain")" ] || refuse "the sandbox's output is cut off"
awk '/^OFFBOX1 / { printf "%s", $3; exit NF != 3 }' "$tmp/plain" >"$tmp/frame" || refuse "the result line is malformed"
[ "$(sha256 <"$tmp/frame")" = "$(awk '/^OFFBOX1 / { print $2 }' "$tmp/plain")" ] || refuse "the result does not match its SHA-256"
base64 --decode <"$tmp/frame" >"$tmp/result" 2>/dev/null &&
    jq -e 'type == "object" and (.files | type) == "object" and (.changed | type) == "array" and (.exit | tostring | test("^[0-9]{1,3}$"))' "$tmp/result" >/dev/null 2>&1 ||
    refuse "the result is malformed"
result() { jq -r "$1" "$tmp/result"; }
[ "$(result .nonce)" = "$nonce" ] || refuse "the result belongs to another run"
[ "$(result .before)" = "$tree" ] || refuse "the sandbox did not test the head's tree"
[ "$(result .after)" = "$tree" ] || refuse "a suite changed the checkout: $(result '.changed | map(tostring) | join(" ")')"

keep() {
    case "$(jq -r --arg k "$1" '.files[$k] | type' "$tmp/result")" in
        null) ;;
        string) jq -j --arg k "$1" '.files[$k]' "$tmp/result" | base64 --decode >"$out/$2" ;;
        *) return 1 ;;
    esac
}
exit_code=$(result .exit)
mkdir "$out/fail-logs" && cp "$tmp/list" "$out/list" && printf '%s\n' "$exit_code" >"$out/exit" &&
    keep log canary.log && keep manifest manifest && keep status canary.status &&
    keep complete fail-logs/.run-complete && keep skips fail-logs/skip-passes.txt || refuse "cannot write the result"

ends_whole() { [ -z "$(tail -c 1 "$1")" ]; }
judge() {
    local log="$out/canary.log" manifest="$out/manifest" skips="$out/fail-logs/skip-passes.txt"
    case "$exit_code" in 0 | 1) ;; *) printf 'void\tthe runner ended with exit %s\n' "$exit_code"; return ;; esac
    [ -f "$log" ] && [ -f "$manifest" ] || { printf 'void\tthe log or the manifest is missing\n'; return; }
    [ -f "$skips" ] || skips=/dev/null
    ends_whole "$manifest" && ends_whole "$skips" || { printf 'void\tthe manifest or the skip list is cut off\n'; return; }
    awk -v code="$exit_code" '
        function void(why) { if (!voided) print "void\t" why; voided = 1; exit }
        function name(p) { sub(/ .*/, "", p); sub(/^\.\//, "", p); return p }
        FILENAME == ARGV[1] { sent[$0]; order[++total] = $0; next }
        FILENAME == ARGV[2] {
            sub(/^\.\//, "")
            if (!($0 in sent) || $0 in skipped) void("the skip list names a path that was not sent, or one twice")
            skipped[$0]; skips++
            next
        }
        FILENAME == ARGV[3] {
            if ($1 == "ran") {
                if (NF != 3 || !(name($3) in sent)) void("the manifest names a path that was not sent")
                rows[name($3)]++; ran[name($3)] = $2
            } else if ($1 == "skip" || $1 == "unrun" || $1 == "notfound") rows[name($2)]++
            next
        }
        /^== Summary ==$/ { summaries++ }
        summaries && /^ PASS: [0-9]+$/ { counts++; want = $2 }
        summaries && /^ skipped=[0-9]+ / { skip_counts++; want_skips = substr($1, 9) }
        /^\[PASS\] / { got++ }
        {
            if (match($0, /^\[[^]]*\] +/)) tag = substr($0, 2, index($0, "]") - 2)
            else if (match($0, /^CAP-[A-Z]+ /)) tag = "CAP"
            else next
            rest = substr($0, RLENGTH + 1)
            suite = name(rest)
            if (tag == "PASS" && rest ~ /^[^ ]+ \([0-9]+s\)$/) { pass[suite]++; seconds[suite] = rest }
            else if (tag == "FAIL" && rest ~ /^[^ ]+ \(rc=[0-9]+, [0-9]+s\)$/) { fail[suite]++; seconds[suite] = rest; rc[suite] = rest; sub(/.*\(rc=/, "", rc[suite]); sub(/,.*/, "", rc[suite]) }
            else if (tag == "RETRY") retry[suite]++
            else other[suite]++
        }
        END {
            if (voided) exit
            if (summaries != 1 || counts != 1 || skip_counts != 1) void("the log has no single whole summary")
            if (got + 0 != want + 0) void("the log has " got + 0 " pass lines, its summary says " want)
            if (skips + 0 != want_skips + 0) void("the skip list has " skips + 0 " suites, the summary says " want_skips)
            for (i = 1; i <= total; i++) {
                s = order[i]
                if (rows[s] != 1 || other[s] || s in skipped) continue
                sub(/.*[ (]/, "", seconds[s]); sub(/s\)$/, "", seconds[s])
                if (pass[s] == 1 && !fail[s] && !retry[s] && ran[s] == "0") print s "\tpass\t0\t" seconds[s]
                if (fail[s] == 1 && !pass[s] && retry[s] <= 1 && ran[s] == rc[s] && rc[s] + 0 >= 1 && rc[s] + 0 <= 123 && code == 1) print s "\tred\t" rc[s] "\t" seconds[s]
            }
        }
    ' "$tmp/list" "$skips" "$manifest" "$log"
}
judge >"$tmp/judged" || refuse "cannot judge the result"
reason=finished
if grep -q '^void' "$tmp/judged"; then
    reason="no verdicts: $(cut -f 2 "$tmp/judged" | plain)"
    echo "pr-check-offbox: $reason" >&2
else
    cp "$tmp/judged" "$tmp/verdicts" || refuse "cannot write the verdicts"
fi
cp "$tmp/verdicts" "$out/verdicts" || refuse "cannot write the verdicts"
