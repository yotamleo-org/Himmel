#!/usr/bin/env bash
# Promise: a session ends the test run it started, with all it left behind, and nothing else on the computer.
# Layer: flow, real sleeping processes. Nearest test: test-proc-tree.sh holds the identity answers, not who may end what.
# Seen failing: every row on main, where the script is missing. Deterministic: waits for a state, own scratch folder, no network.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
RUN="$HERE/own-test-run.sh"
# shellcheck source=himmel-tmp.sh
# shellcheck disable=SC1091
. "$HERE/himmel-tmp.sh"
T="$(himmel_tmp_mkdir own-test-run-suite)" || { echo "FATAL: no scratch folder"; exit 1; }
unset CODEX_THREAD_ID HIMMEL_WORKER_SESSION_MEMORY_MAX
export HIMMEL_TMP_ROOT="$T/root" CLAUDE_CODE_SESSION_ID=session-a
RECORDS="$HIMMEL_TMP_ROOT/own-test-runs"
fails=0
STARTED=()

# shellcheck disable=SC2329
tidy() {
    local p
    for p in ${STARTED[@]+"${STARTED[@]}"}; do kill -KILL "$p" 2>/dev/null; done
    rm -rf "$T"
}
trap tidy EXIT

check() {
    if [ "$2" = "$3" ]; then
        echo "ok - $1"
    else
        echo "FAIL - $1: got [$2] want [$3]"
        fails=$((fails + 1))
    fi
}
alive() {
    case "$1" in ''|*[!0-9]*) echo no-pid; return ;; esac
    case "$(ps -p "$1" -o stat= 2>/dev/null)" in ''|Z*) echo gone ;; *) echo alive ;; esac
}
settled() {
    local i=0
    while [ "$i" -lt 100 ] && [ "$(alive "$1")" = alive ]; do sleep 0.1; i=$((i + 1)); done
    alive "$1"
}
wait_file() {
    local i=0
    while [ "$i" -lt 300 ] && [ ! -s "$1" ]; do sleep 0.1; i=$((i + 1)); done
    [ -s "$1" ] || { echo "FATAL: $1 was never written"; cat "$W/err" 2>/dev/null; exit 1; }
}
pid_of() { wait_file "$W/$1"; cat "$W/$1"; }
keep_tree() {
    local f p
    for f in child grandchild; do
        p="$(pid_of "$f")" || { echo "$p"; exit 1; }
        STARTED[${#STARTED[@]}]=$p
    done
    rm -f "$W/self" "$W/child" "$W/grandchild"
}
new_case() { W="$T/case-$((++CASE))"; mkdir -p "$W"; }
begin() {
    local i=0 p
    bash "$RUN" start "$@" > "$W/out" 2> "$W/err" &
    WRAPPER=$!
    STARTED[${#STARTED[@]}]=$WRAPPER
    p="$(pid_of self)" || { echo "$p"; exit 1; }
    STARTED[${#STARTED[@]}]=$p
    N=""
    while [ "$i" -lt 300 ] && [ -z "$N" ]; do
        N="$(sed -n 's/^own-test-run: run \([0-9]*\); end it with.*/\1/p' "$W/err")"
        [ -n "$N" ] || sleep 0.1
        i=$((i + 1))
    done
    [ -n "$N" ] || { echo "FATAL: the run has no number"; cat "$W/err"; exit 1; }
}
finish() {
    RC=0
    OUT="$(bash "$RUN" end "$1" 2>&1)" || RC=$?
}
CASE=0

cat > "$T/tree.sh" <<'EOF'
bash -c 'sleep 600 & echo "$!" > "$1/grandchild"; wait' _ "$1" &
echo "$!" > "$1/child"
while [ ! -s "$1/grandchild" ]; do sleep 0.05; done
echo "$$" > "$1/self"
wait
EOF
cat > "$T/stubborn.sh" <<'EOF'
trap '' TERM
echo "$$" > "$1/self"
while :; do sleep 1; done
EOF
cat > "$T/detach.sh" <<'EOF'
perl -MPOSIX -e 'POSIX::setsid(); open(F, ">", shift) or die; print F "$$\n"; close F; exec "sleep", "600"' "$1/helper" &
echo "$$" > "$1/self"
wait
EOF
mkdir "$T/bin"
cat > "$T/bin/codex" <<'EOF'
#!/usr/bin/env bash
mkfifo "$1/never"
exec 3<>"$1/never"
echo "$$" > "$1/agent"
read -r _ <&3
EOF
chmod +x "$T/bin/codex"
cat > "$T/agent.sh" <<EOF
"$T/bin/codex" "\$1" &
sleep 600 &
echo "\$!" > "\$1/child"
echo "\$\$" > "\$1/self"
wait
EOF
cp "$T/stubborn.sh" "$T/codex-slow.sh"
mkdir -p "$T/pkg/@openai/codex"
cp "$T/bin/codex" "$T/pkg/@openai/codex/run"
cat > "$T/wrapped.sh" <<EOF
bash --rcfile /dev/null "$T/pkg/@openai/codex/run" "\$1" &
echo "\$\$" > "\$1/self"
wait
EOF
cat > "$T/ends.sh" <<'EOF'
printf 'one\n%s\n' "$1"
printf 'two\n' >&2
exit 7
EOF

rows() {
    local box="$1" neighbour helper agent before other start

    new_case
    bash -- "$T/tree.sh" "$W" > /dev/null 2>&1 &
    neighbour=$!
    STARTED[${#STARTED[@]}]=$neighbour
    pid_of self > /dev/null || exit 1
    keep_tree
    begin "$T/tree.sh" "$W"
    check "$box: the box is the expected one" "$(sed -n 's/^box=//p' "$RECORDS/$N")" "$box"
    check "$box: list names the run" "$(bash "$RUN" list | grep -c "^$N ")" 1
    finish "$N"
    check "$box: end of a hanging run answers 0" "$RC" 0
    check "$box: the hanging script is ended" "$(settled "$(pid_of self)")" gone
    check "$box: its child is ended" "$(settled "$(pid_of child)")" gone
    check "$box: its grandchild is ended" "$(settled "$(pid_of grandchild)")" gone
    check "$box: list is empty afterwards" "$(bash "$RUN" list)" ""
    check "$box: a neighbour with the same command line lives on" "$(alive "$neighbour")" alive

    new_case
    begin "$T/detach.sh" "$W"
    helper="$(pid_of helper)"
    STARTED[${#STARTED[@]}]=$helper
    finish "$N"
    if [ "$box" = scope ]; then
        check "$box: a detached helper is ended" "$(settled "$helper")" gone
    else
        check "$box: a detached helper is left" "$(alive "$helper")" alive
    fi

    new_case
    begin "$T/stubborn.sh" "$W"
    finish "$N"
    check "$box: a script that ignores the polite signal is ended" "$RC $(settled "$(pid_of self)")" "0 gone"

    new_case
    begin "$T/codex-slow.sh" "$W"
    finish "$N"
    check "$box: a test script named after an agent is ended" "$RC $(settled "$(pid_of self)")" "0 gone"

    new_case
    begin "$T/wrapped.sh" "$W"
    agent="$(pid_of agent)"
    STARTED[${#STARTED[@]}]=$agent
    finish "$N"
    check "$box: an agent's package behind an option's value lives on" "$(alive "$agent")" alive

    new_case
    begin "$T/agent.sh" "$W"
    agent="$(pid_of agent)"
    STARTED[${#STARTED[@]}]=$agent
    finish "$N"
    check "$box: a program named codex lives on" "$(alive "$agent")" alive
    check "$box: a program named codex is listed" "$(printf '%s\n' "$OUT" | grep -c "^left $agent ")" 1
    check "$box: the rest beside it is ended" "$RC $(settled "$(pid_of child)")" "1 gone"

    new_case
    begin "$T/tree.sh" "$W"
    other="$(pid_of self)"
    finish 1
    check "$box: an unknown number ends nothing" "$RC $(alive "$other")" "2 alive"
    RC=0; CLAUDE_CODE_SESSION_ID=session-b bash "$RUN" end "$N" >/dev/null 2>&1 || RC=$?
    check "$box: another session's number ends nothing" "$RC $(alive "$other")" "2 alive"
    RC=0; env -u CLAUDE_CODE_SESSION_ID bash "$RUN" end "$N" >/dev/null 2>&1 || RC=$?
    check "$box: no session number ends nothing" "$RC $(alive "$other")" "2 alive"
    before="$(cat "$RECORDS/$N")"
    printf 'session=session-a\nbox=%s\n' "$box" > "$RECORDS/$N"
    finish "$N"
    check "$box: a broken record ends nothing" "$RC $(alive "$other")" "2 alive"
    printf '%s\n' "$before" > "$RECORDS/$N"
    finish "$N"
    check "$box: the whole record ends it again" "$RC $(settled "$other")" "0 gone"

    new_case
    before="$(ls "$RECORDS")"
    RC=0; OUT="$(bash "$RUN" start "$T/ends.sh" 'a  b $HOME' 2> "$W/err")" || RC=$?
    # shellcheck disable=SC2016
    check "$box: end code and output come through" "$RC $OUT" "7 one"$'\n''a  b $HOME'
    check "$box: the script's own errors come through" "$(grep -cx two "$W/err")" 1
    check "$box: a finished run leaves no record" "$(ls "$RECORDS")" "$before"

    [ "$box" = group ] || return 0
    new_case
    begin "$T/tree.sh" "$W"
    other="$(pid_of self)"
    keep_tree
    start="$(date +%s)"
    while [ "$(($(date +%s) - start))" -lt 2 ]; do sleep 0.2; done
    set -m
    bash -- "$T/tree.sh" "$W" > /dev/null 2>&1 &
    neighbour=$!
    set +m
    STARTED[${#STARTED[@]}]=$neighbour
    keep_tree
    before="$(cat "$RECORDS/$N")"
    printf "%s\n" "$before" | sed "s/^pid=.*/pid=$neighbour/" > "$RECORDS/$N"
    finish "$N"
    check "$box: a reused process number lives on" "$RC $(alive "$neighbour")" "2 alive"
    printf '%s\n' "$before" > "$RECORDS/$N"
    kill -KILL "$other"
    settled "$other" > /dev/null
    finish "$N"
    check "$box: after its first process has ended a group is only listed" "$RC $(printf '%s\n' "$OUT" | grep -c '^left ')" "1 2"
}

new_case
for first in -- -c "$T/not-there"; do
    RC=0; bash "$RUN" start "$first" "touch $W/x" > /dev/null 2> "$W/err" || RC=$?
    check "start refuses the first word $first" "$RC $(grep -c 'refused:' "$W/err")" "2 1"
done
check "a refused start runs nothing" "$([ -e "$W/x" ] && echo there || echo absent)" absent

RC=0
jq -cn '{tool_name:"Bash",tool_input:{command:"kill -9 1234"}}' | bash "$REPO/scripts/hooks/block-destructive-commands.sh" > /dev/null 2>&1 || RC=$?
check "the check still refuses the raw form" "$RC" 2

if [ -f /sys/fs/cgroup/cgroup.controllers ] && systemd-run --user --scope --quiet --collect --slice-inherit -p MemoryMax=12G -p MemorySwapMax=12G -- true > /dev/null 2>&1; then
    rows scope
    new_case
    real="$(command -v systemd-run)"
    mkdir "$W/bin"
    cat > "$W/bin/systemd-run" <<EOF
#!/bin/sh
case "\$*" in *himmel-test-run-*) grep -c 'end it with' "$W/err" > "$W/early" ;; esac
exec "$real" "\$@"
EOF
    chmod +x "$W/bin/systemd-run"
    PATH="$W/bin:$PATH" begin "$T/stubborn.sh" "$W"
    check "scope: the number is printed only when the run can be ended" "$(cat "$W/early")" 0
    finish "$N"
    check "scope: that run is ended by its number" "$RC $(settled "$(pid_of self)")" "0 gone"
else
    echo "SKIP - scope rows: this computer has no user systemd with cgroup v2"
fi
mkdir "$T/no-systemd"
printf '#!/bin/sh\nexit 1\n' > "$T/no-systemd/systemd-run"
chmod +x "$T/no-systemd/systemd-run"
PATH="$T/no-systemd:$PATH"
rows group

[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "all rows pass"
