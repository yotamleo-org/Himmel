#!/usr/bin/env bash
# test-arm-resume-at-pty.sh -- an `at`-launched claude worker has
# stdin=/dev/null and no tty, so it exits at the first idle cross-session
# message (five fleet workers lost 2026-09-05). The at body now runs claude under
# a pty with its stdin held open (scripts/lib/pty-run.sh).
#
# Everything here uses a STUB claude -- a real arm launches a real paid
# session. The at job body comes from `arm-resume.sh --dry-run` (the same
# $launch_lines the real `at` heredoc receives) and is executed with stdin
# redirected from /dev/null, exactly as atd runs it.
#
# RED control: on the pre-fix body the stub sees stdin=no-tty and an immediate
# EOF; the P1/P2 assertions below fail there and pass only with the pty.
#
# Usage: bash scripts/handover/test-arm-resume-at-pty.sh
# Exit:  0 = all pass, 1 = one or more failures.
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ARM="$SCRIPT_DIR/arm-resume.sh"
LIB="$SCRIPT_DIR/../lib/pty-run.sh"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/arm-resume-at-pty.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT
. "$SCRIPT_DIR/../lib/fleet-slots-shield.sh"
fleet_slots_shield "$TMP" || exit 1
export ARM_RESUME_LOG_DIR="$TMP/arm-logs"
export CADENCE_USAGE_CACHE="$TMP/bank-cache.json" CLAUDE_USAGE_CACHE="$TMP/bank-cache.json"
export SKILL_TELEMETRY_DIR="$TMP/telemetry"
export WORKSPACE_TRUST_CONFIG="$TMP/claude-trust.json"
export HIMMEL_FLOW_RUNS_LEDGER="$TMP/flow-runs.jsonl"
unset HIMMEL_HEADROOM_PROXY HEADROOM_BIN ARMAUTOMERGE 2>/dev/null || true
mkdir -p "$TMP/dotenv-empty"
export ARM_RESUME_DOTENV_ROOT="$TMP/dotenv-empty"

FAILED=0
assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then echo "PASS $label"
    else echo "FAIL $label -- expected '$expected', got '$actual'"; FAILED=$((FAILED + 1)); fi
}
assert_contains() {
    case "$3" in *"$2"*) echo "PASS $1" ;; *) echo "FAIL $1 -- missing: $2"; FAILED=$((FAILED + 1)) ;; esac
}
assert_not_contains() {
    case "$3" in *"$2"*) echo "FAIL $1 -- unexpectedly contains: $2"; FAILED=$((FAILED + 1)) ;; *) echo "PASS $1" ;; esac
}

WORK_REPO="$TMP/work-repo"
mkdir -p "$WORK_REPO"
git init -q "$WORK_REPO"
HANDOVER_DIR="$TMP/statedocs/handovers"
mkdir -p "$HANDOVER_DIR"
git init -q "$TMP/statedocs"
future_time() { python3 -c 'import datetime; print((datetime.datetime.now()+datetime.timedelta(minutes=30)).strftime("%H:%M"))'; }
make_handover() {
    local path="$HANDOVER_DIR/handover-$RANDOM.md"
    printf -- '---\nsession_kind: test\nresume_cwd: %s\n---\n# Test handover\n' "$WORK_REPO" > "$path"
    printf '%s' "$path"
}

SCHED_STUB="$TMP/sched-stub"
mkdir -p "$SCHED_STUB"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SCHED_STUB/atq"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SCHED_STUB/at"
printf '#!/usr/bin/env bash\nexit 1\n' > "$SCHED_STUB/powershell"
chmod +x "$SCHED_STUB/atq" "$SCHED_STUB/at" "$SCHED_STUB/powershell"
export FLEET_PS_CMD="$SCHED_STUB/atq"

STUB_BIN="$TMP/stub-bin"
mkdir -p "$STUB_BIN"
cat > "$STUB_BIN/claude" <<'EOF'
#!/usr/bin/env bash
{
    if [ -t 0 ]; then echo tty0=yes; else echo tty0=no; fi
    echo "size=$(stty size 2>/dev/null || echo none)"
    echo "armauto=${ARMAUTOMERGE-unset}"
    echo "argc=$#"
    for a in "$@"; do printf 'arg=%s\n' "$a"; done
    SECONDS=0; IFS= read -r -t 3 _line; rc=$?
    if [ "$rc" -gt 128 ] || [ "$SECONDS" -ge 2 ]; then echo stdin=idle; else echo stdin=eof; fi
} > "$CLAUDE_REC"
exit 3
EOF
chmod +x "$STUB_BIN/claude"
cp "$STUB_BIN/claude" "$TMP/claude-stub-orig"

at_body() {
    env PATH="$SCHED_STUB:$PATH" OSTYPE=linux-gnu bash "$ARM" --time "$(future_time)" \
        --handover "$(make_handover)" --dry-run "$@" 2>&1 \
      | awk '/^DRY arm-resume: would at -t/{on=1; next} /^    CMD$/{on=0} on{sub(/^    /,""); print}'
}
run_body() {
    local planned made="" rc
    planned=$(printf '%s\n' "$2" | grep -o 'TMPDIR=[^ ]*' | head -n 1)
    planned=${planned#TMPDIR=}
    if [ -n "$planned" ] && [ ! -d "$planned" ]; then mkdir -p "$planned" && made="$planned"; fi
    env PATH="$STUB_BIN:$PATH" CLAUDE_REC="$3" "$1" -c "$2" </dev/null >"$TMP/job.out" 2>&1
    rc=$?
    [ -z "$made" ] || rmdir "$made" 2>/dev/null
    return "$rc"
}

HAVE_SCRIPT=0; command -v script >/dev/null 2>&1 && HAVE_SCRIPT=1; HAVE_PTY=$HAVE_SCRIPT
if [ "$HAVE_SCRIPT" -eq 1 ] && [ -r "$LIB" ]; then
    # shellcheck source=/dev/null
    if ! ( . "$LIB"; _himmel_pty_run true </dev/null >/dev/null 2>&1 ); then
        HAVE_PTY=0
        echo "SKIP P1-P6/Q1-Q2: script(1) cannot allocate a pty on this host (no controlling tty)"
    fi
fi

BODY=$(at_body)
assert_contains "P0 dry-run yields an at body" "cd " "$BODY"
assert_contains "P0 body still launches claude with the worker argv" "--autocompact" "$BODY"

if [ "$HAVE_PTY" -eq 1 ]; then
    REC="$TMP/rec1"; run_body sh "$BODY" "$REC"; rc=$?
    R=$(cat "$REC" 2>/dev/null)
    assert_contains "P1 claude sees a tty on stdin under an at-shaped job" "tty0=yes" "$R"
    assert_contains "P2 claude idles instead of reading EOF (survives an idle message)" "stdin=idle" "$R"
    assert_eq "P3 claude's exit code is the job's exit code" "3" "$rc"
    assert_not_contains "P3b pty size is not 0x0" "size=0 0" "$R"
    assert_contains "P4 the worker argv (-n <name> ...) reaches claude" "arg=-n" "$R"
    assert_contains "P4 no ARMAUTOMERGE leaks into a default arm" "armauto=unset" "$R"

    BODY_AM=$(at_body --automerge)
    REC="$TMP/rec2"; run_body sh "$BODY_AM" "$REC"
    assert_contains "P5 env-prefix grant reaches claude through the pty function" "armauto=1" "$(cat "$REC" 2>/dev/null)"

    if command -v dash >/dev/null 2>&1; then
        REC="$TMP/rec3"; run_body dash "$BODY" "$REC"
        assert_contains "P6 the body is POSIX-sh clean: dash also gets a live pty" "stdin=idle" "$(cat "$REC" 2>/dev/null)"
    fi
else
    echo "SKIP P1-P6: script(1) not on PATH"
fi

if [ -r "$LIB" ]; then
    # shellcheck disable=SC1090
    . "$LIB"
    ARGS_REC="$TMP/args-rec"
    # shellcheck disable=SC2016  # the stub's own $@/$a must stay literal here
    printf '#!/usr/bin/env bash\nfor a in "$@"; do printf "[%%s]\\n" "$a"; done > "$CLAUDE_REC"\nexit 0\n' > "$STUB_BIN/claude"
    export CLAUDE_REC="$ARGS_REC" PATH="$STUB_BIN:$PATH"
    if [ "$HAVE_PTY" -eq 1 ]; then
        EVIL="\$(touch $TMP/pwned)"
        _himmel_pty_run claude "it's" 'a "b"' "$EVIL" '' 'x y  z' </dev/null
        GOT=$(cat "$ARGS_REC")
        WANT=$(printf '[%s]\n' "it's" 'a "b"' "$EVIL" '' 'x y  z')
        assert_eq "Q1 hostile/empty/spaced args survive the pty hop verbatim" "$WANT" "$GOT"
        if [ -e "$TMP/pwned" ]; then
            echo "FAIL Q2 an arg was executed"; FAILED=$((FAILED + 1))
        else
            echo "PASS Q2 no arg was executed"
        fi
    fi
    if [ "$HAVE_SCRIPT" -eq 1 ]; then
        MKF_STUB="$TMP/mkfifo-stub"; mkdir -p "$MKF_STUB"
        export REAL_MKFIFO STUB_LOG="$TMP/mkfifo"
        REAL_MKFIFO=$(command -v mkfifo)
        cat > "$MKF_STUB/mkfifo" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$STUB_LOG.args"
for _a in "$@"; do _last=$_a; done
ls -ld "$(dirname "$_last")" | cut -c1-10 >> "$STUB_LOG.dirmode"
exec "$REAL_MKFIFO" "$@"
EOF
        chmod +x "$MKF_STUB/mkfifo"
        (umask 000; TMPDIR="$TMP" PATH="$MKF_STUB:$PATH" _himmel_pty_run claude one </dev/null)
        assert_contains "Q4 the pty fifo is created mode 600 regardless of umask" "-m 600" "$(cat "$TMP/mkfifo.args" 2>/dev/null)"
        assert_eq "Q5 the fifo sits in a private 0700 directory, not bare in a shared TMPDIR" "drwx------" "$(cat "$TMP/mkfifo.dirmode" 2>/dev/null)"
        LEFT=0; for _d in "$TMP"/himmel-pty.*; do [ -e "$_d" ] && LEFT=$((LEFT + 1)); done
        assert_eq "Q5b no private fifo dir is left behind" "0" "$LEFT"

        BSD_DIR="$TMP/bsd-script"; mkdir -p "$BSD_DIR"
        cat > "$BSD_DIR/script" <<'EOF'
#!/bin/sh
case $1 in --version) echo "script: illegal option -- -" >&2; exit 1 ;; esac
flags=$1; shift
case $flags in *e*) [ -n "${BSD_NO_E-}" ] && { echo "script: illegal option -- e" >&2; exit 1; } ;; esac
shift
echo "flags=$flags" >> "$BSD_LOG"
"$@"; rc=$?
case $flags in *e*) exit "$rc" ;; *) exit 0 ;; esac
EOF
        chmod +x "$BSD_DIR/script"
        export BSD_LOG="$TMP/bsd.log"; : > "$BSD_LOG"
        printf '#!/bin/sh\nexit 7\n' > "$BSD_DIR/claude"; chmod +x "$BSD_DIR/claude"
        PATH="$BSD_DIR:$PATH" HIMMEL_PTY_SCRIPT_CMD="$BSD_DIR/script" _himmel_pty_run claude one </dev/null; rc=$?
        assert_eq "Q6 BSD dialect passes the child's exit status through (-e)" "7" "$rc"
        assert_contains "Q6 BSD dialect was invoked with -qe" "flags=-qe" "$(cat "$BSD_LOG")"
        : > "$BSD_LOG"
        PATH="$BSD_DIR:$PATH" BSD_NO_E=1 HIMMEL_PTY_SCRIPT_CMD="$BSD_DIR/script" _himmel_pty_run claude one </dev/null; rc=$?
        assert_eq "Q7 BSD script without -e still launches (falls back to -q)" "0" "$rc"
        assert_contains "Q7 fallback invocation is plain -q" "flags=-q" "$(cat "$BSD_LOG")"

        Q8_TMP="$TMP/q8-tmp"; mkdir -p "$Q8_TMP"
        Q8_REC="$TMP/q8-holder.pid"; : > "$Q8_REC"
        cat > "$BSD_DIR/script-q8" <<'EOF'
#!/bin/sh
case $1 in --version) echo "script: illegal option -- -" >&2; exit 1 ;; esac
shift 2
[ "$1" = true ] && exit 0
i=0
while [ ! -s "$Q8_REC" ] && [ "$i" -lt 100 ]; do
    cat "$TMPDIR"/himmel-pty.*/holder > "$Q8_REC" 2>/dev/null
    [ -s "$Q8_REC" ] || sleep 0.05
    i=$((i + 1))
done
"$@"
EOF
        chmod +x "$BSD_DIR/script-q8"
        export Q8_REC
        TMPDIR="$Q8_TMP" PATH="$BSD_DIR:$PATH" HIMMEL_PTY_SCRIPT_CMD="$BSD_DIR/script-q8" _himmel_pty_run claude one </dev/null; rc=$?
        assert_eq "Q8 the BSD branch returns the stub's status" "7" "$rc"
        Q8_HOLDER=$(cat "$Q8_REC")
        assert_eq "Q8 the stub saw the holder pid" "yes" "$([ -n "$Q8_HOLDER" ] && echo yes || echo no)"
        Q8_ALIVE=yes
        for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
            kill -0 "$Q8_HOLDER" 2>/dev/null || { Q8_ALIVE=no; break; }
            sleep 0.05
        done
        [ "$Q8_ALIVE" = no ] || kill "$Q8_HOLDER" 2>/dev/null
        assert_eq "Q8 no holder sleep outlives the launch" "no" "$Q8_ALIVE"
        Q8_LEFT=0; for _d in "$Q8_TMP"/himmel-pty.*; do [ -e "$_d" ] && Q8_LEFT=$((Q8_LEFT + 1)); done
        assert_eq "Q8 no private dir is left behind" "0" "$Q8_LEFT"
    fi
    : > "$ARGS_REC"
    HIMMEL_PTY_SCRIPT_CMD="$TMP/no-such-script" _himmel_pty_run claude one 'two words' </dev/null 2>"$TMP/fb.err"; rc=$?
    assert_eq "Q3 no script(1): claude still launches bare, rc passes through" "0" "$rc"
    assert_eq "Q3 no script(1): argv intact" "$(printf '[one]\n[two words]')" "$(cat "$ARGS_REC")"
    assert_contains "Q3 no script(1): says the worker is un-messageable" "WITHOUT a pty" "$(cat "$TMP/fb.err")"
else
    echo "FAIL Q0 scripts/lib/pty-run.sh missing"; FAILED=$((FAILED + 1))
fi

CS_BASH=""
for _b in /usr/bin/bash /bin/bash; do [ -x "$_b" ] && { CS_BASH="$_b"; break; }; done
CS="$TMP/cs"
mkdir -p "$CS/cg/user.slice/user-$UID.slice/user@$UID.service"
printf '%s\n' "cpuset cpu io memory pids" > "$CS/cg/user.slice/user-$UID.slice/user@$UID.service/cgroup.controllers"
printf '#!%s\nprintf "%%s\\n" "$*" >> "%s/busctl-calls"\nexit 0\n' "$CS_BASH" "$CS" > "$CS/busctl"
# shellcheck disable=SC2016  # the stub's $ expands when the stub runs
printf '#!%s\nprintf "x\\n" >> "%s/timeout-calls"\nwhile [ "${1:-}" = -k ]; do shift 3; done\nexec "$@"\n' "$CS_BASH" "$CS" > "$CS/timeout"
chmod 755 "$CS/busctl" "$CS/timeout"
CS_SD="$(cd -P "$(dirname "$ARM")" && pwd -P)"
CS_WRAP="$CS_SD/fleet-slice-exec.sh"
cs_tree() {
    local t="$1" e b
    mkdir -p "$t/scripts/handover"
    for e in "$CS_SD/../.."/* "$CS_SD/../.."/.[!.]*; do b="${e##*/}"; [ "$b" = scripts ] || [ -e "$t/$b" ] || ln -s "$e" "$t/$b"; done
    for e in "$CS_SD/.."/*; do b="${e##*/}"; [ "$b" = handover ] || ln -s "$e" "$t/scripts/$b"; done
    for e in "$CS_SD"/*; do
        b="${e##*/}"
        case "$b" in arm-resume.sh|headed-arm.sh|fleet-slice-exec.sh) ;; *) ln -s "$e" "$t/scripts/handover/$b" ;; esac
    done
    cp "$CS_SD/arm-resume.sh" "$CS_SD/headed-arm.sh" "$t/scripts/handover/"
    [ "${2:-}" = nowrapper ] || [ ! -e "$CS_WRAP" ] || cp "$CS_WRAP" "$t/scripts/handover/"
    return 0
}

cs_at() {
    local arm="$1"; shift
    env -u HEADED_ARM_CPUSLICE HEADED_ARM_BUSCTL="$CS/busctl" HEADED_ARM_TIMEOUT="$CS/timeout" HEADED_ARM_CGROUP_ROOT="$CS/cg" \
        PATH="$SCHED_STUB:$PATH" OSTYPE=linux-gnu bash "$arm" --time "$(future_time)" --handover "$(make_handover)" --dry-run "$@" 2>&1 \
      | awk '/^DRY arm-resume: would at -t/{on=1; next} /^    CMD$/{on=0} on{sub(/^    /,""); print}'
}
BODY_CS=$(cs_at "$ARM")
assert_contains "CS1 the at prelude defines claude() through the wrapper inside _himmel_pty_run" "claude() { _himmel_pty_run $CS_BASH -p $CS_WRAP $CS/busctl $CS/timeout $ARM_RESUME_LOG_DIR/HIMMEL-Resume-" "$BODY_CS"
assert_contains "CS1 the wrapper is behind a readable test" "if [ -r $CS_WRAP ]; then" "$BODY_CS"
assert_contains "CS1 the launch lines are untouched: claude still gets the worker argv" "--autocompact" "$BODY_CS"
assert_contains "CS1 the pty-less branch keeps the wrapper too" "claude() { $CS_BASH -p $CS_WRAP" "$BODY_CS"

if [ "$HAVE_PTY" -eq 1 ]; then
    cp "$TMP/claude-stub-orig" "$STUB_BIN/claude"
    BODY_CS_AM=$(cs_at "$ARM" --automerge)
    rm -f "$CS/busctl-calls"
    REC="$TMP/rec-cs1"; rm -f "$REC"; run_body sh "$BODY_CS_AM" "$REC"
    R=$(cat "$REC" 2>/dev/null)
    assert_contains "CS2 under /bin/sh the stub claude is reached with a tty" "tty0=yes" "$R"
    assert_contains "CS2 the env prefix (ARMAUTOMERGE=1) reaches the stub claude through the wrapper" "armauto=1" "$R"
    assert_contains "CS2 the stub busctl, not the system one, was called by the wrapper" "StartTransientUnit" "$(cat "$CS/busctl-calls" 2>/dev/null)"

    cs_tree "$TMP/cs-tree"
    BODY_DEL=$(cs_at "$TMP/cs-tree/scripts/handover/arm-resume.sh")
    rm -f "$TMP/cs-tree/scripts/handover/fleet-slice-exec.sh"
    REC="$TMP/rec-cs3"; rm -f "$REC"; run_body sh "$BODY_DEL" "$REC"
    assert_contains "CS3 the wrapper deleted after the arm: the stub claude still runs" "argc=" "$(cat "$REC" 2>/dev/null)"
    cs_tree "$TMP/cs-mut"
    # shellcheck disable=SC2016  # the pattern is literal text
    sed 's/if \[ -r \$q_cs_wrap \]; then/if true; then/g' "$TMP/cs-mut/scripts/handover/arm-resume.sh" > "$TMP/cs-mut/mut.new" && mv "$TMP/cs-mut/mut.new" "$TMP/cs-mut/scripts/handover/arm-resume.sh"
    if cmp -s "$ARM" "$TMP/cs-mut/scripts/handover/arm-resume.sh"; then echo "FAIL CS3 mutation (ii) changed nothing"; FAILED=$((FAILED + 1)); fi
    BODY_MUT=$(cs_at "$TMP/cs-mut/scripts/handover/arm-resume.sh")
    rm -f "$TMP/cs-mut/scripts/handover/fleet-slice-exec.sh"
    REC="$TMP/rec-cs3m"; rm -f "$REC"; run_body sh "$BODY_MUT" "$REC"
    assert_eq "CS3 mutation (ii): without the [ -r ] guard the deleted-wrapper row goes RED (claude never runs)" "none" "$([ -e "$REC" ] && echo ran || echo none)"
else
    echo "SKIP CS2-CS3: script(1) cannot allocate a pty on this host"
fi

echo "---"
if [ "$FAILED" -gt 0 ]; then echo "FAILED: $FAILED case(s)"; exit 1; fi
echo "PASS all cases"
exit 0
