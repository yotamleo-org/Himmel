#!/usr/bin/env bash
# scripts/himmel/phase-entry.sh - answer one hook-table entry with the himmel runtime, and with today's command on any fault of the runtime.
# standalone-cli: operator — named by a hook table; run by hand to probe one entry.
# Usage: phase-entry.sh <event> <name> <limit-seconds> <today's command>, call on stdin. Platform guard: POSIX bash 3.2+, sources scripts/lib/resolve-node.sh in a subshell; jq or node checks an answer.
# shellcheck disable=SC2329  # the functions are run by name, through start and the traps
set -u

since=''
[ "${BASH_VERSINFO[0]}" -lt 5 ] || since=${EPOCHREALTIME:-}
since=${since//[!0-9]/}

event=${1:-} name=${2:-} limit=${3:-} today=${4:-}

ok=0
[ "${HIMMEL_ENTRY_VERDICT-}" != 1 ] || ok=90
unset HIMMEL_ENTRY_VERDICT
leave() { [ "$1" != 0 ] || exit "$ok"; exit "$1"; }

give_up() {
    printf 'himmel phase entry: %s\n' "$1" >&2
    case "$event" in PreToolUse|PermissionRequest|UserPromptSubmit) exit 2 ;; esac
    exit 0
}
[ -n "$today" ] || give_up "usage: phase-entry.sh <event> <name> <limit-seconds> <command>"

bin=${HOME:-}/.himmel/phase/himmel

pinned_events='PreToolUse PermissionRequest UserPromptSubmit'
work=${HOME:-}/.himmel/phase/.call.$$.$RANDOM$RANDOM
entry="${CLAUDE_PROJECT_DIR:-}/scripts/himmel/phase/$name"
case "$name" in himmel-ops-*) entry=${0%/*}/phase/$name ;; esac
job='' dog='' status=''

pinned() { case " $pinned_events " in *" $event "*) return 0 ;; esac; return 1; }
chain() { case "$name" in shell-chain|himmel-ops-before|agy-shell|agy-shell-outside|agy-read) ;; *) return 1 ;; esac; }
has_pin=''
find_pin() {
    local line=''
    while IFS= read -r line; do
        case "$line" in "export PHASE_PIN_ENTRY='$name "*) has_pin=1 ;; esac
    done 2>/dev/null < "${CLAUDE_PROJECT_DIR:-}/scripts/hooks/lib/phase-pin.sh"
}
by_pin() { pinned || [ -n "$has_pin" ]; }
SHARES='record-subagent-state=1-1 shell-chain=2-10 read-checks=2-10 himmel-ops-before=2-10 agy-shell=2-10 agy-shell-outside=2-10 agy-read=2-10 +before=1-5 +other=2-10'
single() { ! chain && case "$event" in PreToolUse|PermissionRequest) ;; *) return 1 ;; esac; }

answered() {
    local status=''
    IFS= read -r status 2>/dev/null < "$work/status"
    case "$status" in 0|42) return 0 ;; esac
    return 1
}
tick=${HOME:-}/.himmel/phase/.tick
nap() {
    if [ "${BASH_VERSINFO[0]}" -ge 4 ] && [ -p "$tick" ] && [ ! -L "$tick" ] && [ -r "$tick" ] && [ -w "$tick" ]; then
        IFS= read -r -t "$1" _ 2>/dev/null <> "$tick"
    else
        sleep "$1"
    fi
}
start() {
    local seconds=$1
    shift
    set -m
    { "$@" < /dev/null > /dev/null 2>&1 & } 2>/dev/null
    job=$!
    { { nap "$seconds"; ! answered || nap 0.3; [ ! -d "$work" ] || : > "$work.late"; end_job; } < /dev/null > /dev/null 2>&1 & } 2>/dev/null
    dog=$!
    set +m
}
end_job() {
    local polls=0
    kill -TERM -- "-$job" 2>/dev/null
    while kill -0 "$job" 2>/dev/null && [ "$polls" -lt 10 ] && [ "$SECONDS" -le "$((${share:-9} + 1))" ]; do
        sleep 0.1 # kill-after-ok: the grace is bounded by the entry's deadline; a program still there is killed
        polls=$((polls + 1))
    done
    kill -9 -- "-$job" 2>/dev/null
}
finish() {
    wait "$job" 2>/dev/null
    rc=$?
    [ ! -e "$work.late" ] || kill -9 -- "-$job" 2>/dev/null
    kill -9 -- "-$dog" 2>/dev/null
    wait "$dog" 2>/dev/null
    job='' dog=''
}
stop() {
    [ -z "$dog" ] || kill -9 -- "-$dog" 2>/dev/null
    [ -z "$job" ] || end_job
}

log_today() {
    mkdir -p "${HOME:-}/.himmel/log" && printf 'time=%s entry=%s event=%s status=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$name" "$event" "$1" >> "${HOME:-}/.himmel/log/today.log"
}

printf -v restore %q "${CLAUDE_PROJECT_DIR:-.}"
restore="restore it (this drops your own changes to these two files): git -C $restore checkout HEAD -- scripts/hooks/run-hook-with-bash.js scripts/lib/run-node.sh"
repair="Run it again. If it is refused again, the lines above say what failed; repair it in your own terminal. If Node is missing, install it. If the hook runner is broken, $restore"

# https://docs.anthropic.com/en/docs/claude-code/hooks: a call is blocked only on exit 2
today_ends() {
    local code=$1 said=${2:-yes}
    if single; then job=''; else [ -z "$job" ] || finish; fi
    pinned || leave "$code"
    case "$said$code" in yes0|yes2) printf '%s' "$out"; leave "$code" ;; esac
    printf '%s' "$out" >&2
    if [ "$code" -gt 128 ]; then
        local signal
        signal=$(kill -l "$code" 2>/dev/null) || signal=unknown
        printf 'himmel phase entry: today'\''s command was ended by signal %s (%s), which is no answer, so the call is refused. %s\n' "$((code - 128))" "$signal" "$repair" >&2
        exit 2
    fi
    printf 'himmel phase entry: today'\''s command ended with code %s, which is no answer, so the call is refused. %s\n' "$code" "$repair" >&2
    record_end "$code" 2
}
record_end() {
    start 1 log_today "$1"
    if single; then job=''; else finish; fi
    leave "$2"
}

# https://docs.anthropic.com/en/docs/claude-code/hooks: stdout is read as an answer on exit 0, so it is held until the code is known
uses_runner() { case "$today" in *scripts/hooks/run-hook-with-bash.js*) return 0 ;; esac; return 1; }
runner_whole() {
    local root=${CLAUDE_PROJECT_DIR:-}
    uses_runner || return 0
    [ -s "$root/scripts/hooks/run-hook-with-bash.js" ] || return 1
    [ ! -e "$root/scripts/lib/run-node.sh" ] || [ -s "$root/scripts/lib/run-node.sh" ]
}

today_runs() {
    local code said=yes
    ! pinned || runner_whole || give_up "the hook runner is empty or missing, so this call is refused; in your own terminal, $restore"
    pinned || { command -p sh -c "$today"; today_ends "$?"; }
    local ask=$today
    ! uses_runner || ask="RUN_NODE_VERDICT=1 RUN_NODE_ASKED_BY=\$\$; export RUN_NODE_VERDICT RUN_NODE_ASKED_BY; $today"
    out=$(command -p sh -c "$ask"; c=$?; printf x; exit "$c")
    code=$?
    out=${out%x}
    ! uses_runner || case "$code" in 90) code=0 ;; 91) code=1 ;; 92) code=2 ;; 0|2) said=no ;; esac
    today_ends "$code" "$said"
}

trap 'rm -rf "$work" "$work.late" < /dev/null > /dev/null 2>&1 &' EXIT

live_line() {
    local live=${HOME:-}/.himmel/phase/live e='' n p i b rest mode
    [ -e "$live" ] || [ -L "$live" ] || return 1
    [ -f "$live" ] && [ ! -L "$live" ] && [ -O "$live" ] || return 2
    mode=$(stat -c %a "$live" 2>/dev/null || stat -f %Lp "$live" 2>/dev/null)
    case "$mode" in ''|*[2367]?|*[2367]) return 2 ;; esac
    while IFS=' ' read -r e n p i b rest; do
        [ "$e" = "$event" ] && { [ "$e.$n" = "$name" ] || [ "$n" = "$name" ]; } && [ -n "$b" ] && [ -z "$rest" ] && listed="$p $i $b"
    done 2>/dev/null < "$live"
    [ -z "$e" ] || return 2
    [ -n "$listed" ] || return 1
}

log_fault() {
    local dir="${HOME:-}/.himmel/log" log session='' port='' why='' more='' pattern='"session_id"[[:space:]]*:[[:space:]]*"([A-Za-z0-9._-]{1,100})"'
    log="$dir/fallback.log"
    [[ $(cat <&3) =~ $pattern ]] && session=${BASH_REMATCH[1]}
    mkdir -p "$dir" || return 0
    case "$1" in pin|pin-changed|list-behind) [ -z "$session" ] || ! awk -v c="cause=$1" -v s="session=$session" '$4 == c && $6 == s { f = 1 } END { exit !f }' "$log" 2>/dev/null || return 0 ;; esac
    [ ! -f "$work/report.why" ] || { { IFS= read -r port; IFS= read -r why; } < "$work/report.why"; more=" port=$port why=$why"; }
    printf 'time=%s entry=%s event=%s cause=%s status=%s session=%s%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$name" "$event" "$1" "$2" "${session:--}" "$more" >> "$log"
}

[ -e "$bin" ] || today_runs
listed='' bad_list=''
chain || pinned || find_pin
if ! chain && [ -z "$has_pin" ]; then
    live_line
    case $? in 0) ;; 1) today_runs ;; *) bad_list=1 ;; esac
fi
made=''
{ made=$(mktemp -d "$work.XXXXXX"); } 2>/dev/null && work=$made
if [ -z "$made" ] || ! (printf '%65536s' '' > "$work/in") 2>/dev/null; then
    start 1 log_fault no-room - 3< /dev/null
    today_runs
fi
if ! command -v cat >/dev/null 2>&1; then
    start 1 log_fault no-room - 3< /dev/null
    today_runs
fi
trap 'stop; give_up "interrupted"' HUP INT TERM
{ command cat > "$work/in"; kept=$?; } 2>/dev/null
if [ "$kept" -ne 0 ]; then
    start 1 log_fault not-kept - 3< /dev/null
    printf 'himmel phase entry: the call could not be kept whole (a full disk or a read error), it is refused. Run it again\n' >&2
    exit 2
fi

run_today() {
    trap - HUP INT TERM
    today_runs < "$work/in"
    # shellcheck disable=SC2317  # reached only when the kept file can't be opened
    give_up "the kept call could not be read, run it again"
}

fall_back() {
    local src=/dev/null
    [ ! -f "$work/in" ] || src=$work/in
    start 1 log_fault "$1" "$2" 3< "$src"
    run_today
}

program_stat() {
    stat -L -c '%s %i %y %z' "$bin" 2>/dev/null || stat -L -f '%z %i %Fm %Fc' "$bin"
}

pin_program() {
    local system_name=''
    case "${2-$(command -p uname -sm)}" in
        'Linux x86_64') system_name=linux_amd64 ;;
        'Linux aarch64') system_name=linux_arm64 ;;
        'Darwin arm64') system_name=darwin_arm64 ;;
        'Darwin x86_64') system_name=darwin_amd64 ;;
    esac
    LC_ALL=C awk -v name="$name" -v system_name="$system_name" '
        function no() { bad = 1; exit 1 }
        function hex(s) { return length(s) == 64 && s !~ /[^0-9a-f]/ }
        NR == 1 { if ($0 != "# shellcheck shell=bash") no(); next }
        NR == 2 { program = substr($0, 26); if (index($0, "export PHASE_PIN_PROGRAM=") != 1 || !hex(program)) no(); next }
        !wrapped && index($0, "export PHASE_PIN_PROGRAM_") == 1 {
          if (split(substr($0, 26), pair, "=") != 2 || pair[1] !~ /^(darwin|linux)_(amd64|arm64)$/ || !hex(pair[2]) || pair[1] "" <= system_last "") no()
          if (system_last == "") program = ""
          system_last = pair[1]
          if (pair[1] == system_name) program = pair[2]
          next
        }
        !wrapped { if (index($0, "export PHASE_PIN_WRAPPER=") != 1 || !hex(substr($0, 26))) no(); wrapped = 1; next }
        { if (index($0, "export PHASE_PIN_ENTRY=\047") != 1 || substr($0, length($0)) != "\047") no()
          value = substr($0, 25, length($0) - 25)
          if (split(value, part, " ") != 3 || value != part[1] " " part[2] " " part[3]) no()
          if (part[1] !~ /^[A-Za-z0-9-]+([.][A-Za-z0-9-]+)?$/ || !hex(part[2]) || !hex(part[3]) || part[1] "" <= last "") no()
          last = part[1]
          if (last == name) { found = 1; index_sha = part[2] } }
        END { if (bad || !wrapped || !found || program == "") exit 1; print program, index_sha }
    ' "$1"
}

sha_of() {
    local got
    if command -v sha256sum >/dev/null 2>&1; then got=$(sha256sum < "$1"); else got=$(shasum -a 256 < "$1"); fi # read-sink-ok: only a checksum leaves; callers pass the entry's index and the program
    printf '%s' "${got%% *}"
}

check_sums() {
    local index=$1 check='' blob=''
    sums=''
    IFS= read -r check 2>/dev/null < "$entry.checks" || [ -n "$check" ] || return 1
    case "$check" in ''|*/*) return 1 ;; esac
    blob=$(git hash-object --no-filters -- "${CLAUDE_PROJECT_DIR:-}/scripts/hooks/$check") || return 1
    [ -n "$index" ] || index=$(sha_of "$entry.json")
    [ -n "$index" ] || return 1
    sums="$index $blob"
}

one_check() {
    local first='' second=''
    { IFS= read -r first; IFS= read -r second; } 2>/dev/null < "$entry.checks"
    [ -n "$first" ] && [ -z "$second" ]
}

record_sum() {
    HOME=/dev/null jq -r '.pins["scripts/hooks/lib/phase-pin.sh"] // empty' < "$1" # read-sink-ok: the session record; the caller has checked the session id's characters
}

renew_sum() (
    case "$0" in */*) lib=${0%/*}/../hooks/hook-integrity.js ;; *) lib=../hooks/hook-integrity.js ;; esac
    found=$(node_path) || exit 1
    PATH=$found HIMMEL_HOOK_INTEGRITY_BYPASS_OK='' node -e 'const h = require(require("path").resolve(process.argv[1])); process.exit(h.verifyProjectHookIntegrity(process.argv[2], process.argv[3]).ok ? 0 : 1)' "$lib" "$1" "$2"
)

noted() {
    local head='' session='' dir pin note first='' kept='' body='' now system
    chain || [ -n "$has_pin" ] || return 1
    IFS= read -r -n 4096 head 2>/dev/null < "$work/in" || [ -n "$head" ] || return 1
    [[ $head =~ ^\{\"session_id\":\"([A-Za-z0-9_-]{1,128})\" ]] || return 1
    session=${BASH_REMATCH[1]}
    dir=${HIMMEL_HOOK_INTEGRITY_DIR:-${HOME:-}/.claude/himmel/hook-integrity}
    pin=${CLAUDE_PROJECT_DIR:-}/scripts/hooks/lib/phase-pin.sh
    note=$dir/$session.phase-pin
    [ -f "$note" ] && [ -f "$dir/$session.json" ] && [ ! "$dir/$session.json" -nt "$note" ] && [ -f "$pin" ] || return 1
    ! IFS= read -r -d '' body 2>/dev/null < "$pin" || return 1
    { IFS= read -r first; IFS= read -r -d '' kept; } 2>/dev/null < "$note"
    [ -n "$body" ] && [ "$kept" = "$body" ] || return 1
    now=$(program_stat) || return 1
    system=$(command -p uname -sm) && [ -n "$system" ] && [ "${first#* * }" = "$system $now" ]
}

pinned_ok() {
    local session dir pin blob now want got note index said held kept='' system
    ! noted || return 0
    [ "${BASH_VERSINFO[0]}" -lt 4 ] || [ -e "$tick" ] || mkfifo -m 600 "$tick" 2>/dev/null
    session=$(HOME=/dev/null jq -r '.session_id // empty' < "$work/in")
    case "$session" in ''|*[!A-Za-z0-9_-]*) return 7 ;; esac
    dir=${HIMMEL_HOOK_INTEGRITY_DIR:-${HOME:-}/.claude/himmel/hook-integrity}
    pin=${CLAUDE_PROJECT_DIR:-}/scripts/hooks/lib/phase-pin.sh
    cat "$pin" > "$work/pin" 2>/dev/null || return 7
    blob=$(git hash-object --no-filters -- "$work/pin") || return 7
    held=$(record_sum "$dir/$session.json")
    [ -n "$held" ] || return 7
    [ "$held" = "$blob" ] || { renew_sum "$pin" "$session" && [ "$(record_sum "$dir/$session.json")" = "$blob" ]; } || return 7
    ! IFS= read -r -d '' kept 2>/dev/null < "$work/pin" || return 7
    case "$kept" in *$'\n') ;; *) return 7 ;; esac
    system=$(command -p uname -sm) && [ -n "$system" ] || return 7
    want=$(pin_program "$work/pin" "$system") || return 7
    index=${want#* } want=${want% *}
    ! single || one_check || return 11
    [ -z "$listed" ] || { check_sums "$index" && [ "$listed" = "$want $index ${sums#* }" ]; } || return 12
    now=$(program_stat) || return 10
    note=$dir/$session.phase-pin
    said="$blob $want $system"
    held=''
    [ ! -e "$note" ] || IFS= read -r held 2>/dev/null < "$note"
    case "$held" in
        "$said "*) [ "$held" = "$said $now" ] || return 10 ;;
        *)
            got=$(sha_of "$bin")
            [ "$got" = "$want" ] || return 10
            [ "$(program_stat)" = "$now" ] || return 10 ;;
    esac
    printf '%s\n%s' "$said $now" "$kept" > "$work/note" && mv -f "$work/note" "$note" || return 10 # prim-ok: the entry runs on machines with no shared lib loaded
}

placed_ok() {
    local placed=${HOME:-}/.himmel/phase/placed now line size='' mtime=''
    [ ! -L "$bin" ] || return 1
    now=$(stat -c '%s %Y' "$bin" 2>/dev/null || stat -f '%z %m' "$bin" 2>/dev/null) || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        [ "$line" != "size=${now% *}" ] || size=1
        [ "$line" != "mtime=${now#* }" ] || mtime=1
    done 2>/dev/null < "$placed"
    [ -n "$size" ] && [ -n "$mtime" ]
}

prepare() {
    if by_pin; then pinned_ok; else placed_ok || return 6; [ -z "$listed" ] || listed_after_a_call || return 12; fi
}

listed_after_a_call() {
    local program='' line
    while IFS= read -r line; do case "$line" in sha256=*) program=${line#sha256=} ;; esac; done < "${HOME:-}/.himmel/phase/placed"
    check_sums '' && [ "$listed" = "$program $sums" ]
}

one_object() {
    if command -v jq >/dev/null 2>&1; then HOME=/dev/null jq -es 'length == 1 and (.[0] | type == "object")' < "$1" >/dev/null 2>&1 # read-sink-ok: $1 is this script's own scratch file
    elif command -v node >/dev/null 2>&1; then node -e 'const o = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); process.exit(o && typeof o === "object" && !Array.isArray(o) ? 0 : 1)' "$1" >/dev/null 2>&1
    else
        return 1
    fi
}

report_fits() {
    local check ran want='' got=''
    while IFS= read -r check || [ -n "$check" ]; do want+="ran $check"$'\n'; done 2>/dev/null < "$entry.checks"
    [ -n "$want" ] && [ -f "$work/report" ] || return 1
    if [ "$1" != deny ]; then
        ! LC_ALL=C IFS= read -r -d '' got 2>/dev/null < "$work/report" || return 1
        [ "$got" = "$want$1"$'\n' ]
    else
        printf '%s' "$want" > "$work/want"
        ran=$(grep -cE '^(ran|fault) ' "$work/report")
        [ "$ran" -ge 1 ] || return 1
        head -n "$ran" "$work/want" > "$work/upto"
        check=$(tail -n 1 "$work/upto")
        [ "$(tail -n 2 "$work/report" | head -n 1)" = "$check" ] || return 1
        printf 'deny %s\n' "${check#ran }" >> "$work/upto"
        mv -f "$work/upto" "$work/want"
        sed 's/^fault /ran /' "$work/report" > "$work/as-ran"
        cmp -s "$work/want" "$work/as-ran"
    fi
}

count_answer() {
    { [ -d "${HOME:-}/.himmel/log" ] || mkdir -p "${HOME:-}/.himmel/log"; } && printf 'entry=%s\n' "$name" >> "${HOME:-}/.himmel/log/answered.log"
}

node_path() (
    case "$0" in */*) lib=${0%/*}/../lib/resolve-node.sh ;; *) lib=../lib/resolve-node.sh ;; esac
    [ -r "$lib" ] || lib=${0%/*}/resolve-node.sh
    [ -r "$lib" ] || exit 1
    # shellcheck source=../lib/resolve-node.sh
    . "$lib"
    node=$(resolve_node) && [ -n "$node" ] || exit 1
    IFS=:
    set -f
    for d in "${node%/*}" ${RUN_NODE_EXTRA_PATH_DIRS-/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${HOME:-}/.local/bin:${HOME:-}/.bun/bin}; do
        [ -n "$d" ] || continue
        case ":$PATH:" in *":$d:"*) ;; *) PATH="${PATH:+$PATH:}$d" ;; esac
    done
    printf '%s' "$PATH"
)

ask() {
    local status reason
    trap : TERM
    HIMMEL_ENTRY_WHY=$work/report.why GOMAXPROCS=2 PATH=$check_path "$bin" hook --harness claude --event "$event" --index "$entry.json" --report "$work/report" ${left_ms:+--left-ms "$left_ms"} < "$work/in" > "$work/out" 2> "$work/err"
    status=$?
    printf '%s' "$status" > "$work/status"
    case "$status" in
        0)
            single || [ ! -s "$work/out" ] || one_object "$work/out" || return 3
            report_fits allow || return 4
            count_answer
            return 0 ;;
        42)
            [ ! -s "$work/out" ] || one_object "$work/out" || return 3
            if ! single && ! grep -q '[^[:space:]]' "$work/err"; then
                reason=$(HOME=/dev/null jq -r '.hookSpecificOutput.permissionDecisionReason // .reason // empty' < "$work/out" 2> "$work/unread")
                [ -n "$reason" ] || return 3
                printf '%s\n' "$reason" > "$work/err"
            fi
            report_fits deny || return 4
            count_answer
            return 2 ;;
        45) return 8 ;;
        2|43|44) ;;
        *)
            single && [ "$status" -le 125 ] || return 5
            report_fits "end $status" || return 4
            count_answer
            return 6 ;;
    esac
    return 5
}

emit() {
    local text=''
    LC_ALL=C IFS= read -r -d '' text 2>/dev/null < "$1" || : # read-sink-ok: this script's own scratch files
    printf '%s' "$text"
}

used=0
time_left() {
    local now spent
    if [ -n "$since" ]; then
        now=${EPOCHREALTIME//[!0-9]/}
        spent=$(((now - since) / 1000))
    else
        spent=$((SECONDS * 1000))
    fi
    [ "$spent" -ge "$used" ] || spent=$((share * 1000))
    used=$spent
    left=$((share * 1000 - spent))
    [ -n "$since" ] || left=$((left - 1000))
}

start_within() {
    local nap
    printf -v nap '%d.%03d' "$(((left - 500) / 1000))" "$(((left - 500) % 1000))"
    start "$nap" "$1"
}

[ -z "$bad_list" ] || fall_back list -

case "$limit" in ''|*[!0-9]*) fall_back bad-limit - ;; esac
share=$((10#$limit / 3))
kind=+other
case "$event" in PreToolUse|PermissionRequest) kind=+before ;; esac
case " $SHARES" in *" ${name#*.}="*) kind=${name#*.} ;; esac
span=" $SHARES" span=${span#*" $kind="} span=${span%% *}
[ "$share" -ge "${span%-*}" ] || share=${span%-*}
[ "$share" -le "${span#*-}" ] || share=${span#*-}
[ "$share" -lt "$((10#$limit))" ] || fall_back short-limit -

time_left
late='time'
if by_pin; then
    late='pin-time'
    [ "$left" -le 3000 ] || left=3000
fi
[ "$left" -gt 500 ] || fall_back time -
start_within prepare
finish
[ ! -e "$work.late" ] || fall_back "$late" -
case "$rc" in
    0) ;;
    6) fall_back changed - ;;
    7) fall_back pin - ;;
    10) fall_back pin-changed - ;;
    11) fall_back checks - ;;
    12) fall_back list-behind - ;;
    *) run_today ;;
esac

check_path=$(node_path) || fall_back no-node -
time_left
[ "$left" -gt 500 ] || fall_back time -
left_ms=''
! by_pin || left_ms=$left
start_within ask
finish
status=-
IFS= read -r status 2>/dev/null < "$work/status" || :
[ ! -e "$work.late" ] || fall_back time "$status"
case "$rc" in
    0) emit "$work/out"; emit "$work/err" >&2; leave 0 ;;
    2) emit "$work/out"; emit "$work/err" >&2; exit 2 ;;
    6)
        emit "$work/out" >&2; emit "$work/err" >&2
        printf 'himmel phase entry: the check ended with code %s, which is no answer, so the call is refused. %s\n' "$status" "$repair" >&2
        record_end "$status" 2 ;;
    3) fall_back broken-answer "$status" ;;
    4) fall_back report "$status" ;;
    8) run_today ;;
    *) fall_back status "$status" ;;
esac
