#!/usr/bin/env bash
# test-google-pool.sh — offline self-test for google-pool.sh: the real program over a fake ssh whose machines are folders.
# Usage: test-google-pool.sh [case...]
# Promise: a check runs only on a machine of ours that shows our host key, and never once the money is used up.
# shellcheck disable=SC2015,SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
# shellcheck source=../../lib/himmel-tmp.sh
. "$REPO/scripts/lib/himmel-tmp.sh" || exit 1
command -v jq >/dev/null 2>&1 && command -v flock >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1 || { echo "SKIP google-pool: needs jq, flock and timeout"; exit 0; }
WORK="$(himmel_tmp_mkdir google-pool-test)" || exit 1
HOLDER=""
trap '[ -z "$HOLDER" ] || kill "$HOLDER" 2>/dev/null; rm -rf "$WORK"' EXIT

FAILED=0 PASSED=0
made_up_key() { printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI'; printf "$1%.0s" $(seq 43); }
HOSTKEY=$(made_up_key M) OTHER_KEY=$(made_up_key N)
check() {
    local label="$CASE_NAME: $1"
    shift
    if "$@"; then PASSED=$((PASSED + 1)); echo "PASS $label"; else
        FAILED=$((FAILED + 1))
        echo "FAIL $label (rc=${rc:-}) $(tail -c 600 "$CASE/err" 2>/dev/null)"
    fi
}

new_case() {
    CASE_NAME="$1" CASE="$WORK/$1" POOL="$HERE/google-pool.sh" rc=""
    STATE="$CASE/home/.himmel/state"
    mkdir -p "$CASE/bin" "$STATE" "$CASE/leases" "$CASE/payload/sub" "$CASE/far/g1" "$CASE/far/g2" || exit 1
    echo inner >"$CASE/payload/sub/file"
    echo 12.5 >"$CASE/money"
    settings '.'
    own_settings "$(jq -n --arg key "$HOSTKEY" '{policy: {PREPUBLISH_GOOGLE_HOSTKEY: $key}}')"
    echo "$HOSTKEY" | tee "$CASE/far/g1.key" >"$CASE/far/g2.key"
    printf '#!/usr/bin/env bash\ncase_dir=%q\n%s\n' "$CASE" 'echo "$*" >>"$case_dir/ssh.log"
command=${!#} where=${*: -2:1} known="" alias=""
for word in "$@"; do case "$word" in HostKeyAlias=*) alias=${word#*=} ;; UserKnownHostsFile=*) known=${word#*=} ;; esac; done
far="$case_dir/far/g${where##*.}"
grep -qxF "$alias $(cat "$far.key")" "$known" || { echo "Host key verification failed." >&2; exit 255; }
if [ "$command" = "sudo -n true" ]; then [ ! -e "$far.down" ]; exit; fi
[ ! -e "$far.lost" ] || exit 255
[ ! -e "$far.cut" ] || exec env HOME="$far" bash -c "$command" < <(head -c 60)
exec env HOME="$far" bash -c "$command"' >"$CASE/bin/ssh" && chmod +x "$CASE/bin/ssh"
}
settings() {
    jq -n --arg c "$CASE" '{login: "runner", key: ($c + "/key"), lease_dir: ($c + "/leases"), stop_file: ($c + "/stop"), money_file: ($c + "/money"), money_stop: 50,
        machines: [{name: "g1", address: "192.0.2.1"}, {name: "g2", address: "192.0.2.2"}]} | '"$1" >"$STATE/google-pool.json"
}
own_settings() { printf '%s\n' "$1" >"$CASE/home/.himmel/config.json"; }
raw() { env -i PATH="${TOOLS:-$CASE/bin:$PATH}" HOME="$CASE/home" bash "$POOL" "$@" >"$CASE/out" 2>"$CASE/err"; rc=$?; }
pool() {
    local wait_secs="$1"
    shift
    raw run --payload "$CASE/payload" --timeout "${LIMIT:-30}" --wait-secs "$wait_secs" -- "$@"
}
hold() {
    flock -o "$CASE/leases/$1.lease" sleep "$2" &
    HOLDER=$!
    until ! flock -n "$CASE/leases/$1.lease" true; do sleep 0.1; done
}
release() { kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null; HOLDER=""; }
copy() {
    mkdir -p "$CASE/copy/scripts/vm/google" && cp -R "$REPO/scripts/lib" "$CASE/copy/scripts/" && sed "$1" "$HERE/google-pool.sh" >"$CASE/copy/scripts/vm/google/google-pool.sh" &&
        ! cmp -s "$HERE/google-pool.sh" "$CASE/copy/scripts/vm/google/google-pool.sh" || { echo "FAIL $CASE_NAME: a line that this test replaces is gone"; exit 1; }
    POOL="$CASE/copy/scripts/vm/google/google-pool.sh"
}

rc_is() { [ "$rc" = "$1" ]; }
says() { grep -qF -- "$1" "$CASE/err"; }
printed() { [ "$(cat "$CASE/out")" = "$1" ]; }
asked() { [ "$(sed -n 's/.*@192[.]0[.]2[.]\([0-9]\) sudo -n true$/g\1/p' "$CASE/ssh.log" 2>/dev/null | tr '\n' ' ')" = "$1" ]; }
started() { [ "$(grep -c 'offbox-run' "$CASE/ssh.log" 2>/dev/null)" = "$1" ]; }
no_ssh() { [ ! -e "$CASE/ssh.log" ]; }
clean() { [ -z "$(find "$CASE/far" -name '.offbox-run*')" ] && [ -z "$(find "$STATE" -name 'prim.??????')" ]; }
gone() {
    for _ in $(seq 100); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.1; done
    return 1
}
closed() {
    pool 0 true
    check "$1: exit 125" rc_is 125
    check "$1: the reason" says "$2"
    check "$1: no machine is asked" no_ssh
}

case_runs() {
    mkdir "$CASE/far/g1/.offbox-run.oldone"
    pool 0 bash -c 'cat sub/file; echo "$1"; echo told >&2; exit 7' x 'two  words $HOME'
    check "the command's exit code" rc_is 7
    check "the payload and the arguments arrive" printed 'inner
two  words $HOME'
    check "what it says to stderr comes back" says told
    check "the machine and its address are named" says 'google-pool: leased g1 192.0.2.1'
    check "only the first machine is asked" asked 'g1 '
    check "nothing is left, on either side" clean
    printf 'line\n' | pool 0 cat
    check "the command gets an empty input" printed ''
}
case_options() {
    local want="-T -F none -i $CASE/key -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=OWN/known_hosts -o GlobalKnownHostsFile=/dev/null"
    want="$want -o HostKeyAlias=himmel-last-check -o ForwardAgent=no -o ClearAllForwardings=yes -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=4 runner@192.0.2.1"
    pool 0 true
    sed "s#$STATE/prim\.......#OWN#" "$CASE/ssh.log" >"$CASE/calls"
    check "the first call" test "$(sed -n 1p "$CASE/calls")" = "$want sudo -n true"
    check "the second call has the same options" test "$(sed -n 2p "$CASE/calls" | cut -c "1-${#want}")" = "$want"
}
case_host_key() {
    local value refused="Google is closed: the host key of our machines"
    echo "$OTHER_KEY" >"$CASE/far/g1.key"
    pool 60 echo ran
    check "a machine with another key counts as not answering" says 'google-pool: g1 does not answer'
    check "the next one runs it" printed ran
    echo "$OTHER_KEY" >"$CASE/far/g2.key"
    pool 0 echo ran
    check "only foreign machines: exit 125" rc_is 125
    check "only foreign machines: no run" printed ''
    printf 'himmel-last-check %s\n' "$OTHER_KEY" >"$CASE/known"
    settings '.known_hosts = $c + "/known"'
    pool 0 echo ran
    check "a known-hosts file that the list names doesn't count" rc_is 125
    check "no run there either" printed ''
    raw run --payload "$CASE/payload" --google-hostkey "$OTHER_KEY" -- echo ran
    check "the argument names the key for one run" printed ran
    echo "$HOSTKEY" | tee "$CASE/far/g1.key" >"$CASE/far/g2.key"
    rm "$CASE/ssh.log"
    for value in '{"policy":{}}' '{"policy":{"PREPUBLISH_GOOGLE_HOSTKEY":""}}' '{"policy"' ''; do
        own_settings "$value"
        closed "no value: ${value:-an empty file}" "$refused isn't set"
    done
    for value in "$HOSTKEY comment" "$HOSTKEY"$'\n'"$OTHER_KEY" "$HOSTKEY"$'\n' "${HOSTKEY%?}" "${HOSTKEY}M" "ssh-rsa ${HOSTKEY#* }" "himmel-last-check $HOSTKEY" "* $HOSTKEY" "${HOSTKEY#* }"; do
        own_settings "$(jq -n --arg key "$value" '{policy: {PREPUBLISH_GOOGLE_HOSTKEY: $key}}')"
        closed "the form '$(printf '%q' "$value" | cut -c 1-30)...${#value}'" "$refused has the wrong form"
    done
    own_settings '{"policy":{"PREPUBLISH_GOOGLE_HOSTKEY":["ssh-ed25519"]}}'
    closed "a list" "$refused has the wrong form"
    own_settings "$(jq -n --arg key "$HOSTKEY" '{policy: {PREPUBLISH_GOOGLE_HOSTKEY: $key}}')"
    mv "$CASE/home/.himmel/config.json" "$CASE/config.json" && ln -s "$CASE/config.json" "$CASE/home/.himmel/config.json"
    closed "a linked settings file" "$refused isn't set"
    raw run --payload "$CASE/payload" --google-hostkey "$HOSTKEY x" -- true
    check "an argument in another form is refused" says "$refused has the wrong form"
}
case_never_boat() {
    local list="$STATE/never-boat" number=70002 value
    rm "$STATE/google-pool.json"
    printf '70001 70002\n\n70003\n' >"$list"
    raw never-boat
    check "the numbers, one in a line" printed '70001
70002
70003'
    check "exit 0" rc_is 0
    check "nothing is said" test ! -s "$CASE/err"
    printf '70001' >"$list"
    raw never-boat
    check "without a last line break" printed 70001
    for value in "70001 HIMMEL-$number" $'70001\t70002' $'70001\r\n' '70001,70002' '-1' '# 70001'; do
        printf '%s' "$value" >"$list"
        raw never-boat
        check "$(printf '%q' "$value"): exit 125" rc_is 125
        check "$(printf '%q' "$value"): the reason alone" test "$(cat "$CASE/err" "$CASE/out")" = "google-pool: the never-to-Boat list holds something other than numbers"
    done
    printf '70001\0' >"$list"
    raw never-boat
    check "a zero byte: exit 125" rc_is 125
    for value in '' ' ' $'\n\n'; do
        printf '%s' "$value" >"$list"
        raw never-boat
        check "$(printf '%q' "$value"): the reason alone" test "$rc $(cat "$CASE/err" "$CASE/out")" = "125 google-pool: the never-to-Boat list is empty"
    done
    rm "$list" && mkdir "$list"
    raw never-boat
    check "not readable" test "$rc $(cat "$CASE/err" "$CASE/out")" = "125 google-pool: the never-to-Boat list cannot be read"
    rmdir "$list"
    raw never-boat
    check "missing" test "$rc $(cat "$CASE/err" "$CASE/out")" = "125 google-pool: the never-to-Boat list is missing"
    check "no machine is asked" no_ssh
}
case_closed() {
    rm "$CASE/money"
    closed "no money file" "Google is closed: $CASE/money is missing"
    echo 12 >"$CASE/money" && touch -t 202601010000 "$CASE/money"
    closed "an old money file" "Google is closed: $CASE/money is "
    echo "about 12" >"$CASE/money"
    closed "no number" "Google is closed: $CASE/money is not readable"
    echo 50 >"$CASE/money"
    closed "the stop is spent" "Google is closed: the money is used up"
    echo 050.4 >"$CASE/money"
    closed "a zero in front" "Google is closed: the money is used up"
    echo 49.99 >"$CASE/money" && : >"$CASE/stop"
    closed "the stop file" "Google is closed: the money is used up"
    rm "$CASE/stop"
    pool 0 true
    check "209.99 is spent: control: the run starts" rc_is 0
}
case_settings() {
    local edit
    settings '.login = "made_up_login"'
    pool 0 true
    check "a login with _ in the middle is taken" rc_is 0
    check "a login with _ in the middle reaches ssh" grep -qF ' made_up_login@192.0.2.1 ' "$CASE/ssh.log"
    rm "$CASE/ssh.log"
    for edit in '.login = "-oProxyCommand=x"' '.login = "_made_up"' '.login = "made up"' '.login = "made;up"' '.login = "made@up"' '.login = "made\nup"' '.login = ""' '.login = "a.b"' '.login = "a\n"' '.login = 7' '.key = "key"' '.key = "/a b"' 'del(.lease_dir)' '.stop_file = "/a\nb"' '.money_file = "/a\n"' '.machines = []' 'del(.machines)' \
        '.machines[1].name = "-g2"' '.machines[1].name = "g 2"' '.machines[1].name = "g_2"' '.machines[1].address = "192.0.2.2\n"' '.machines[1].address = "host.example"' '.machines[1].address = "192.0.2.2 -v"' 'del(.machines[1].address)'; do
        settings "$edit"
        closed "$edit" "Google's pool settings are malformed"
    done
    echo '{' >"$STATE/google-pool.json"
    closed "not JSON" "Google's pool settings are malformed"
    settings '.' && mv "$STATE/google-pool.json" "$CASE/elsewhere" && ln -s "$CASE/elsewhere" "$STATE/google-pool.json"
    closed "a link" "Google has no pool settings"
    rm "$STATE/google-pool.json"
    closed "no file" "Google has no pool settings"
    settings '.lease_dir += "/none"'
    closed "no lease folder" "Google's lease folder is missing"
}
case_no_flock() {
    local tool
    mkdir "$CASE/tools" && for tool in bash jq cat date dirname stat uname sed; do ln -s "$(command -v "$tool")" "$CASE/tools/$tool"; done
    TOOLS="$CASE/tools" closed "a computer without flock" "this computer has no flock"
}
case_busy() {
    hold g1 60
    pool 0 echo ran
    check "one is leased: the other one runs it" printed ran
    check "one is leased: it isn't asked" asked 'g2 '
    settings 'del(.machines[1])'
    rm "$CASE/ssh.log"
    pool 2 echo ran
    check "all are leased: exit 75" rc_is 75
    check "all are leased: the reason" says "every machine of Google is busy"
    check "all are leased: none is asked" no_ssh
    release
    hold g1 4
    pool 30 echo ran
    check "one gets free in time: it runs there" printed ran
    release
    copy 's/SECONDS \/ 60/SECONDS \/ 2/g'
    hold g1 60
    pool 8 echo ran
    check "the wait is told" says "waiting for a free machine, "
    : >"$CASE/stop"
    pool 8 echo ran
    check "Google closes during the wait: exit 125" rc_is 125
    release
}
case_lease_is_held() {
    pool 0 bash -c 'flock -n "$1" true; echo "$?"' x "$CASE/leases/g1.lease"
    check "nobody else gets the machine during the run" printed 1
    check "it is free afterwards" flock -n "$CASE/leases/g1.lease" true
}
case_next_machine() {
    : >"$CASE/far/g1.down"
    pool 60 echo ran
    check "no answer: the next one runs it" printed ran
    check "no answer: the first one is named" says "google-pool: g1 does not answer"
    check "no answer: the order" asked 'g1 g2 '
    rm "$CASE/far/g1.down" "$CASE/ssh.log" && : >"$CASE/far/g1.lost"
    pool 60 echo ran
    check "a lost connection: the next one runs it" printed ran
    check "a lost connection: the first one is named" says "the connection to g1 was lost"
    rm "$CASE/far/g1.lost" "$CASE/ssh.log" && : >"$CASE/far/g1.cut"
    pool 60 echo ran
    check "half a payload: the next one runs it" printed ran
    check "half a payload: the reason" says "g1 refuses the run: the payload did not arrive"
    rm "$CASE/far/g1.cut" "$CASE/ssh.log"
    pool 60 bash -c '[ "${HOME##*/}" = g2 ] && echo ran || { echo "offbox-keeper: a tool is missing" >&2; exit 90; }'
    check "a refusal: the next one runs it" printed ran
    check "a refusal: the reason" says "google-pool: g1 refuses the run: a tool is missing"
    rm "$CASE/ssh.log"
    pool 60 bash -c 'echo "offbox-keeper: a tool is missing" >&2; exit 90'
    check "both refuse: exit 125" rc_is 125
    check "both refuse: the reason" says "no machine of Google is left: g2 refuses the run: a tool is missing"
    check "both refuse: each is asked once" asked 'g1 g2 '
    rm "$CASE/ssh.log"
    pool 1 bash -c 'sleep 3; exit 90'
    check "too late for another one: exit 125" rc_is 125
    check "too late for another one: the reason" says "too little time is left for another machine"
    check "too late for another one: one start" started 1
    pool 60 bash -c 'exit 91'
    check "another exit code is final" rc_is 91
    check "nothing is left, on either side" clean
}
case_limit() {
    LIMIT=1 pool 0 sleep 30
    check "exit 124" rc_is 124
    check "one start" started 1
    check "nothing is left, on either side" clean
}
case_far_end_stops() {
    copy 's/read -r -t 120 _/read -r -t 2 _/'
    pool 0 bash -c 'echo "$$" >"$HOME/pid"; exec sleep 60'
    check "no sign of life from here: the command is ended" rc_is 143
    check "no sign of life from here: its process is gone" gone "$(cat "$CASE/far/g1/pid")"
    copy 's/n % 20/n % 1/; s/read -r -t 120 _/read -r -t 4 _/'
    pool 0 bash -c 'sleep 8; echo ran'
    check "control: with signs of life it runs to its end" printed ran
}
case_stopped() {
    local me
    env -i PATH="$CASE/bin:$PATH" HOME="$CASE/home" bash "$POOL" run --payload "$CASE/payload" -- bash -c 'echo "$$" >"$HOME/pid"; exec sleep 60' >"$CASE/out" 2>"$CASE/err" &
    me=$!
    for _ in $(seq 100); do [ ! -s "$CASE/far/g1/pid" ] || break; sleep 0.1; done
    kill -TERM "$me"
    wait "$me"
    rc=$?
    check "the program ends with 143" rc_is 143
    check "its scratch folder is gone" test -z "$(find "$STATE" -name 'prim.??????')"
    check "the machine is free again" flock -w 5 "$CASE/leases/g1.lease" true
    check "the command there ends too" gone "$(cat "$CASE/far/g1/pid")"
}
case_usage() {
    local words
    for words in "" "stop" "run --payload $CASE/payload" "run --payload $CASE/none -- true" "run --payload $CASE/payload --timeout 0 -- true" \
        "run --payload $CASE/payload --wait-secs x -- true" "run --payload $CASE/payload --other 1 -- true" "run -- true"; do
        # shellcheck disable=SC2086
        raw $words
        check "'${words//$CASE/}': exit 2" rc_is 2
    done
    check "no machine is asked" no_ssh
}

all="runs options host_key never_boat closed settings no_flock busy lease_is_held next_machine limit far_end_stops stopped usage"
# shellcheck disable=SC2086
[ "$#" -gt 0 ] || set -- $all
for name in "$@"; do
    name=${name//-/_}
    declare -F "case_$name" >/dev/null || { echo "no case $name"; exit 2; }
    new_case "$name"
    "case_$name"
done
echo "passed: $PASSED, failed: $FAILED"
[ "$FAILED" = 0 ] && [ "$PASSED" -gt 0 ]
