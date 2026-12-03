#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2030,SC2031,SC2123,SC2317,SC2329  # literal $ payloads; PATH scoped to subshells on purpose; cleanup runs via trap
# Tests for scripts/lib/qmd-bounded.sh.
# Usage: bash scripts/lib/test-qmd-bounded.sh
# Hermetic: a sh trampoline stands in for the qmd launcher (node, which forwards
# no signals) and a TERM-ignoring sleep stands in for bun blocked in native
# llama.cpp. No GPU, no qmd install.
# Platform guard: POSIX bash 3.2+.
set -uo pipefail

LIB_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=qmd-bounded.sh
# shellcheck disable=SC1091
. "$LIB_DIR/qmd-bounded.sh"
# shellcheck source=timeout-bin.sh
# shellcheck disable=SC1091
. "$LIB_DIR/timeout-bin.sh"

FAILED=0
assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "PASS $label"
    else
        echo "FAIL $label — expected '$expected', got '$actual'"
        FAILED=$((FAILED + 1))
    fi
}

TMP=$(mktemp -d "${TMPDIR:-/tmp}/qmd-bounded.XXXXXX") || { echo "FAIL could not create temp dir"; exit 1; }
export QMD_EMBED_CIRCUIT_FILE="$TMP/embed-circuit"
# Every grandchild this suite starts writes its pid here; reap them on exit so
# a failing case never leaves the orphan it was testing for.
cleanup() {
    local f
    for f in "$TMP"/*.pid; do
        [ -f "$f" ] && kill -KILL "$(cat "$f")" 2>/dev/null
    done
    rm -rf "$TMP"
}
trap cleanup EXIT

# The trampoline: dies on TERM (as node does) and leaves its child running.
TRAMP="$TMP/tramp.sh"
cat >"$TRAMP" <<'EOF'
#!/bin/sh
pidfile="$1"
( trap '' TERM; exec sleep 30 ) &
echo $! >"$pidfile"
trap 'exit 143' TERM
wait
EOF
chmod +x "$TRAMP"

alive() { kill -0 "$1" 2>/dev/null && echo alive || echo dead; }
pid_of() {
    local n=0
    while [ ! -s "$1" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
    cat "$1"
}

# missing qmd is an error, never an empty search result.
mkdir -p "$TMP/no-qmd" "$TMP/empty-home"
ln -s "$(command -v dirname)" "$TMP/no-qmd/dirname"
missing_out=$(env -i PATH="$TMP/no-qmd" HOME="$TMP/empty-home" /bin/bash "$LIB_DIR/qmd-bounded.sh" collection list 2>&1); missing_rc=$?
assert_eq "missing qmd retains distinct rc" "127" "$missing_rc"
assert_eq "missing qmd prints one diagnostic" "qmd-bounded: qmd not found on PATH" "$missing_out"

# Installed bun-global JS is usable even when qmd itself is off PATH (4814).
mkdir -p "$TMP/empty-home/.bun/install/global/node_modules/@tobilu/qmd/dist/cli"
printf '%s\n' '#!/bin/sh' 'exec /bin/sh "$@"' > "$TMP/no-qmd/bun"
chmod +x "$TMP/no-qmd/bun"
printf '%s\n' 'echo "installed:$*"' > "$TMP/empty-home/.bun/install/global/node_modules/@tobilu/qmd/dist/cli/qmd.js"
for tool in sleep mktemp rm; do ln -s "$(command -v "$tool")" "$TMP/no-qmd/$tool"; done
installed_out=$(env -i PATH="$TMP/no-qmd" HOME="$TMP/empty-home" /bin/bash "$LIB_DIR/qmd-bounded.sh" search cloud -c himmel 2>&1); installed_rc=$?
assert_eq "installed bun-global qmd works off PATH" "installed:search cloud -c himmel|0" "$installed_out|$installed_rc"

export QMD_KILL_GRACE_SECS=1

SLACK_SECS=${QMD_TEST_SLACK_SECS:-10}
within_deadline() {
    local took="$1" deadline="$2"
    [ "$took" -le $(( deadline + QMD_KILL_GRACE_SECS + SLACK_SECS )) ] && echo yes || echo "no (${took}s)"
}
before_deadline() {
    local took="$1" deadline="$2"
    [ "$took" -lt "$deadline" ] && echo yes || echo "no (${took}s)"
}

# an outer deadline for every case that exercises a hang. If
# qmd_bounded regresses so it never returns, the case is killed here and FAILS
# instead of hanging the suite before its assertions and the EXIT cleanup run.
# 124 is also qmd_bounded's own deadline rc, so the outer firing is detected by
# elapsed time. Without a timeout binary a hanging case must not run unbounded
# (timeout-bin.sh): every row that calls `outer` is guarded by
# `hang_row`, which SKIPs it instead.
OUTER_SECS=${QMD_TEST_OUTER_SECS:-20}
hang_row() {
    [ -n "$_TIMEOUT_BIN" ] && return 0
    echo "SKIP $1: no timeout binary to bound a hang"
    return 1
}
outer() {
    local s rc
    s=$(date +%s)
    "$_TIMEOUT_BIN" -k 2 "$OUTER_SECS" "$@"; rc=$?
    if [ $(( $(date +%s) - s )) -ge "$OUTER_SECS" ]; then
        echo "FAIL outer deadline (${OUTER_SECS}s) fired: $1 ..."
        FAILED=$((FAILED + 1))
    fi
    return "$rc"
}
# qmd_bounded as an executable, so `outer` (a timeout binary) can bound it.
BOUNDED="$TMP/bounded.sh"
printf '%s\n' '#!/usr/bin/env bash' ". \"$LIB_DIR/qmd-bounded.sh\"" 'qmd_bounded "$@"' >"$BOUNDED"
chmod +x "$BOUNDED"

# Precondition (the bug): plain timeout returns and the grandchild lives on.
# Needs GNU timeout; macOS ships none and Git Bash may resolve timeout.exe.
case "$(timeout --version 2>/dev/null)" in
    *oreutils*)
        timeout 1 "$TRAMP" "$TMP/plain.pid"  # gnu-ok: guarded by the coreutils check above
        gc=$(pid_of "$TMP/plain.pid")
        sleep 2
        assert_eq "precondition: plain timeout orphans the grandchild" "alive" "$(alive "$gc")" ;;
    *) echo "SKIP precondition: no GNU timeout on PATH" ;;
esac

# T1: the deadline kills the whole group, grandchild included, and rc is 124.
if hang_row T1; then
    start=$(date +%s)
    outer "$BOUNDED" 1 "$TRAMP" "$TMP/t1.pid"; rc=$?
    took=$(( $(date +%s) - start ))
    gc=$(pid_of "$TMP/t1.pid")
    assert_eq "T1 deadline -> rc 124" "124" "$rc"
    assert_eq "T1 grandchild is dead when qmd_bounded returns" "dead" "$(alive "$gc")"
    assert_eq "T1 returns within deadline + grace + slack" "yes" "$(within_deadline "$took" 1)"
fi

# T2: a fast command passes rc and stdout through, and a capture does not wait
# on the watchdog.
start=$(date +%s)
out=$(qmd_bounded 20 sh -c 'echo hi; exit 3'); rc=$?
took=$(( $(date +%s) - start ))
assert_eq "T2 stdout + rc pass through" "hi|3" "$out|$rc"
assert_eq "T2 capture returns without waiting for the deadline" "yes" "$(before_deadline "$took" 20)"

# T2b: stdin reaches the command (bash gives a background job /dev/null), and
# a CLOSED stdin reads as empty instead of hanging a `$(cat)`.
assert_eq "T2b piped stdin reaches the command" "piped" "$(echo piped | qmd_bounded 5 cat)"
out=$(qmd_bounded 3 sh -c 'x=$(cat); echo "[$x]"' <&-); rc=$?
assert_eq "T2b closed stdin reads as empty" "[]|0" "$out|$rc"

# T2c: a PATH without rm (a hermetic probe env) must not read as a fired
# deadline — the fast command still returns at once with its own rc.
mkdir -p "$TMP/norm"
for t in mktemp sleep; do ln -s "$(command -v "$t")" "$TMP/norm/$t"; done
start=$(date +%s)
out=$(PATH="$TMP/norm"; qmd_bounded 20 echo fast); rc=$?
took=$(( $(date +%s) - start ))
assert_eq "T2c no rm on PATH: rc + stdout pass through" "fast|0" "$out|$rc"
assert_eq "T2c no rm on PATH: returns without waiting for the deadline" "yes" "$(before_deadline "$took" 20)"

# T2d: without sleep/mktemp on PATH no watchdog can run; the command must run
# unbounded rather than be killed at once or refused.
mkdir -p "$TMP/nosleep"
out=$(PATH="$TMP/nosleep"; qmd_bounded 20 echo fast 2>/dev/null); rc=$?
assert_eq "T2d no sleep/mktemp on PATH: runs unbounded" "fast|0" "$out|$rc"

# T2e: an errexit caller (qmd-reindex, qmd-staleness) still gets rc 124 and
# no grandchild — a non-zero wait must not abort the subshell early.
if hang_row T2e; then
    rm -f "$TMP/t2e.pid"
    outer bash -c 'set -e; . "$1"; qmd_bounded 1 "$2" "$3"' _ "$LIB_DIR/qmd-bounded.sh" "$TRAMP" "$TMP/t2e.pid"; rc=$?
    gc=$(pid_of "$TMP/t2e.pid")
    assert_eq "T2e errexit caller: deadline -> rc 124" "124" "$rc"
    assert_eq "T2e errexit caller: grandchild is dead" "dead" "$(alive "$gc")"
fi

# T2f: a signal to the caller is forwarded, and a TERM-ignoring grandchild is
# still reaped (the watchdog is not cancelled while it lives).
rm -f "$TMP/t2f.pid"
set -m
bash -c '. "$1"; qmd_bounded 30 "$2" "$3"' _ "$LIB_DIR/qmd-bounded.sh" "$TRAMP" "$TMP/t2f.pid" &
caller=$!
set +m
gc=$(pid_of "$TMP/t2f.pid")
kill -TERM -- "-$caller" 2>/dev/null
wait "$caller" 2>/dev/null
n=0
while [ "$(alive "$gc")" = alive ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
assert_eq "T2f signalled caller: grandchild is reaped" "dead" "$(alive "$gc")"

# T2g: the launcher exits on its own (or is killed by someone else) before the
# deadline and leaves a TERM-ignoring child: the group is reaped anyway.
EXITER="$TMP/exiter.sh"
printf '%s\n' '#!/bin/sh' '( trap "" TERM; exec sleep 30 ) &' 'echo $! >"$1"' 'exit 0' >"$EXITER"
chmod +x "$EXITER"
if hang_row T2g; then
    rm -f "$TMP/t2g.pid"
    outer "$BOUNDED" 30 "$EXITER" "$TMP/t2g.pid"; rc=$?
    gc=$(pid_of "$TMP/t2g.pid")
    assert_eq "T2g launcher exits early: its own rc" "0" "$rc"
    assert_eq "T2g launcher exits early: leftover child is dead" "dead" "$(alive "$gc")"
fi

# T3: deadline 0 runs unbounded; a malformed deadline is refused.
out=$(qmd_bounded 0 sh -c 'echo ok'); rc=$?
assert_eq "T3a deadline 0 runs the command" "ok|0" "$out|$rc"
qmd_bounded 5s true 2>/dev/null; rc=$?
assert_eq "T3b malformed deadline -> rc 2" "2" "$rc"

# T4: the default deadline honours QMD_TIMEOUT_SECS.
assert_eq "T4a default deadline" "3600" "$(unset QMD_TIMEOUT_SECS; qmd_timeout_secs)"
assert_eq "T4b QMD_TIMEOUT_SECS overrides" "7" "$(QMD_TIMEOUT_SECS=7 qmd_timeout_secs)"

# T5: qmd_cmd (the resolver every himmel script calls) routes through the bound.
mkdir -p "$TMP/bin" "$TMP/bun"
printf '#!/bin/sh\nexec "%s" "%s"\n' "$TRAMP" "$TMP/t5.pid" >"$TMP/bin/qmd"
chmod +x "$TMP/bin/qmd"
if hang_row T5; then
    start=$(date +%s)
    PATH="$TMP/bin:$PATH" BUN_INSTALL="$TMP/bun" QMD_TIMEOUT_SECS=1 \
        outer bash -c '. "$1"; qmd_cmd query x' _ "$LIB_DIR/qmd-bin.sh"; rc=$?
    took=$(( $(date +%s) - start ))
    gc=$(pid_of "$TMP/t5.pid")
    assert_eq "T5 qmd_cmd hits the QMD_TIMEOUT_SECS deadline -> rc 124" "124" "$rc"
    assert_eq "T5 qmd_cmd leaves no grandchild" "dead" "$(alive "$gc")"
    assert_eq "T5 returns within deadline + grace + slack" "yes" "$(within_deadline "$took" 1)"
fi

# T6: every himmel script that runs qmd directly (not through qmd_cmd) is
# bounded too. Each gets a hanging qmd and must return by the deadline, having
# really called it, with no grandchild left behind.
SCRIPTS="$(cd "$LIB_DIR/.." && pwd)"
mkdir -p "$TMP/t6bin"
printf '#!/bin/sh\nexec "%s" "%s"\n' "$TRAMP" "$TMP/t6.pid" >"$TMP/t6bin/qmd"
chmod +x "$TMP/t6bin/qmd"
t6_case() {
    local label="$1" gc took start
    shift
    hang_row "T6 $label" || return 0
    rm -f "$TMP/t6.pid"
    start=$(date +%s)
    QMD_TIMEOUT_SECS=1 outer "$@" </dev/null >/dev/null 2>&1
    took=$(( $(date +%s) - start ))
    gc=$(pid_of "$TMP/t6.pid")
    assert_eq "T6 $label called the hanging qmd" "yes" "$([ -n "$gc" ] && echo yes || echo no)"
    assert_eq "T6 $label returns within deadline + grace + slack" "yes" "$(within_deadline "$took" 1)"
    [ -n "$gc" ] && assert_eq "T6 $label leaves no grandchild" "dead" "$(alive "$gc")"
    [ -n "$gc" ] && echo "$gc" >"$TMP/t6-$label.pid"
}
t6_case qmd-staleness bash "$SCRIPTS/luna/qmd-staleness.sh" --qmd-bin "$TMP/t6bin/qmd"
t6_case qmd-reindex bash "$SCRIPTS/luna/qmd-reindex.sh" --qmd-bin "$TMP/t6bin/qmd"
t6_case audit-memory-capture env PATH="$TMP/t6bin:$PATH" MEMDIR="$TMP" \
    LUNA_VAULT_PATH="$TMP" MEMORY_CAPTURE_LOG="$TMP/capture.jsonl" \
    bash "$SCRIPTS/memory/audit-memory-capture.sh"

# T7: executed as a script (the path block-bare-qmd-query.sh names), it runs qmd
# bounded: args and rc pass through, the ad-hoc default deadline is 300 s, and a
# hanging qmd is reaped by QMD_TIMEOUT_SECS.
mkdir -p "$TMP/t7bin"
printf '#!/bin/sh\necho "args=$*" "deadline=$QMD_TIMEOUT_SECS"\nexit 5\n' >"$TMP/t7bin/qmd"
chmod +x "$TMP/t7bin/qmd"
out=$(env -u QMD_TIMEOUT_SECS PATH="$TMP/t7bin:$PATH" BUN_INSTALL="$TMP/bun" \
    bash "$LIB_DIR/qmd-bounded.sh" query -c luna x </dev/null); rc=$?
assert_eq "T7a CLI passes args + rc, default deadline 300" "args=query -c luna x deadline=300|5" "$out|$rc"
bash "$LIB_DIR/qmd-bounded.sh" </dev/null >/dev/null 2>&1; rc=$?
assert_eq "T7b CLI without a verb -> rc 2" "2" "$rc"
if hang_row T7c; then
    cp "$TMP/t5.pid" "$TMP/t5-done.pid"
    rm -f "$TMP/t5.pid"
    start=$(date +%s)
    PATH="$TMP/bin:$PATH" BUN_INSTALL="$TMP/bun" QMD_TIMEOUT_SECS=1 \
        outer bash "$LIB_DIR/qmd-bounded.sh" query x </dev/null >/dev/null 2>&1; rc=$?
    took=$(( $(date +%s) - start ))
    gc=$(pid_of "$TMP/t5.pid")
    assert_eq "T7c CLI hits the deadline -> rc 124" "124" "$rc"
    assert_eq "T7c CLI leaves no grandchild" "dead" "$(alive "$gc")"
    assert_eq "T7c returns within deadline + grace + slack" "yes" "$(within_deadline "$took" 1)"
fi

# T8: executed, a question naming a fleet word is asked in both vocabularies: a search
# becomes a lex-only query without rerank, a query gains its vec line, and
# QMD_VOCAB_EXPAND=0 passes the argv through as given.
mkdir -p "$TMP/t8bin"
printf '#!/bin/sh\nprintf "%%s|" "$@"\n' >"$TMP/t8bin/qmd"
chmod +x "$TMP/t8bin/qmd"
t8() { PATH="$TMP/t8bin:$PATH" BUN_INSTALL="$TMP/bun" bash "$LIB_DIR/qmd-bounded.sh" "$@" </dev/null; }
assert_eq "T8a search expands to a lex-only query" "query|-c|himmel|--no-rerank|--|lex: chief
lex: console|" "$(t8 search -c himmel "the chief")"
assert_eq "T8b query keeps its vec line" "query|--|lex: chief
lex: console
vec: the chief|" "$(t8 query "the chief")"
assert_eq "T8c QMD_VOCAB_EXPAND=0 runs the argv as given" "search|-c|himmel|the chief|" "$(QMD_VOCAB_EXPAND=0 t8 search -c himmel "the chief")"
assert_eq "T8d a question with no fleet word and no filler runs as given" "search|prompt cache|" "$(t8 search "prompt cache")"
assert_eq "T8e a natural question passes through to qmd's own expansion, a dash word quoted" "query|--|how does the waiter wake \"-p\"|query|how does the waiter wake|" "$(t8 query "how does the waiter wake -p")$(t8 query "how does the waiter wake")"
assert_eq "T8f a search naming no fleet word keeps its verb and words, a dash word quoted" "search|--|how does the waiter wake \"-p\"|search|how does the waiter wake|" "$(t8 search "how does the waiter wake -p")$(t8 search "how does the waiter wake")"

mkdir -p "$TMP/t10bin"
printf '%s\n' '#!/bin/sh' \
    'case "$T10_MODE" in' \
    '  busy-ok) echo "SQLiteError: database is locked" >&2; echo "result: doc.md"; exit 0 ;;' \
    '  busy-124) echo "SQLiteError: database is locked" >&2; exit 124 ;;' \
    '  busy-143) echo "SQLiteError: database is locked" >&2; exit 143 ;;' \
    'esac' \
    'if [ -n "$T10_WRITER_PID" ] && kill -0 "$T10_WRITER_PID" 2>/dev/null; then' \
    "  cat >&2 <<'DDL'" \
    '25 |     CREATE TABLE IF NOT EXISTS processor_outputs (' \
    '26 |       collection TEXT NOT NULL, source TEXT NOT NULL, path TEXT NOT NULL, hash TEXT NOT NULL, current INTEGER NOT NULL DEFAULT 1,' \
    '30 |   `)).immediate();' \
    '           ^' \
    'SQLiteError: database is locked' \
    '       code: "SQLITE_BUSY"' \
    'DDL' \
    '  exit 1' \
    'fi' \
    'case "$*" in *boom*) echo "qmd: some other failure" >&2; exit 3 ;; esac' \
    'echo "result: doc.md"' >"$TMP/t10bin/qmd"
chmod +x "$TMP/t10bin/qmd"
t10() { PATH="$TMP/t10bin:$PATH" BUN_INSTALL="$TMP/bun" QMD_VOCAB_EXPAND=0 bash "$LIB_DIR/qmd-bounded.sh" "$@" </dev/null 2>&1 | grep -v '^qmd-jina-gate:'; return "${PIPESTATUS[0]}"; }
sleep 30 &
T10_WRITER_PID=$!
export T10_WRITER_PID
for verb in query search; do
    out=$(t10 "$verb" -c luna x); rc=$?
    assert_eq "T10 $verb on a busy index -> rc 75" "75" "$rc"
    case "$out" in
        *processor_outputs* | *CREATE\ TABLE* | *SQLITE_BUSY*) shown=schema-sql ;;
        *) shown=clean ;;
    esac
    assert_eq "T10 $verb on a busy index never prints the schema SQL" "clean" "$shown"
    case "$out" in
        *"qmd-bounded: qmd index busy"*) named=yes ;;
        *) named=no ;;
    esac
    assert_eq "T10 $verb on a busy index names the busy index" "yes" "$named"
done
assert_eq "T10 the busy message is one line" "1" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
kill "$T10_WRITER_PID" 2>/dev/null
wait "$T10_WRITER_PID" 2>/dev/null
out=$(t10 query -c luna x); rc=$?
assert_eq "T10 control: the same query once the writer is gone returns its result, rc 0" "result: doc.md|0" "$out|$rc"
out=$(t10 query -c luna boom); rc=$?
assert_eq "T10 control: an ordinary failure keeps its rc and text" "qmd: some other failure|3" "$out|$rc"
out=$(PATH="$TMP/t10bin:$PATH" BUN_INSTALL="$TMP/bun" QMD_VOCAB_EXPAND=0 bash "$LIB_DIR/qmd-bounded.sh" query -c luna x </dev/null 2>/dev/null); rc=$?
assert_eq "T10 control: a success keeps its result on stdout" "result: doc.md|0" "$out|$rc"
out=$(T10_MODE=busy-ok PATH="$TMP/t10bin:$PATH" BUN_INSTALL="$TMP/bun" QMD_VOCAB_EXPAND=0 bash "$LIB_DIR/qmd-bounded.sh" query -c luna x </dev/null 2>"$TMP/t10err"); rc=$?
case "$(cat "$TMP/t10err")" in *"qmd-bounded: qmd index busy"*) named=yes ;; *) named=no ;; esac
assert_eq "T10 a success with busy text on stderr keeps rc 0, its result on stdout and no busy line" "result: doc.md|0|no" "$out|$rc|$named"
out=$(T10_MODE=busy-124 t10 query -c luna x); rc=$?
assert_eq "T10 a deadline rc 124 with busy text on stderr stays 124 with qmd's own text" "SQLiteError: database is locked|124" "$out|$rc"
out=$(T10_MODE=busy-143 t10 query -c luna x); rc=$?
assert_eq "T10 a signal rc 143 with busy text on stderr stays 143 with qmd's own text" "SQLiteError: database is locked|143" "$out|$rc"
unset T10_WRITER_PID

if command -v qmd >/dev/null 2>&1; then
    T9="$TMP/t9"
    mkdir -p "$T9/corpus" "$T9/cfg/qmd" "$T9/cache"
    printf '%s\n' 'claude -p runs one prompt and exits.' >"$T9/corpus/flag-doc.md"
    printf '%s\n' 'claude starts an interactive session.' >"$T9/corpus/other.md"
    t9() {
        env -u QMD_EMBED_MODEL -u QMD_RERANK_MODEL -u QMD_GENERATE_MODEL \
            INDEX_PATH="$T9/index.sqlite" QMD_INDEX_PATH="$T9/index.sqlite" XDG_CONFIG_HOME="$T9/cfg" \
            XDG_CACHE_HOME="$T9/cache" QMD_CONFIG_DIR="$T9/cfg/qmd" QMD_TIMEOUT_SECS=60 "$@" </dev/null 2>/dev/null
    }
    t9 qmd collection add "$T9/corpus" --name t9 >/dev/null
    t9_out=$(t9 bash "$LIB_DIR/qmd-bounded.sh" search -c t9 --files "claude -p")
    assert_eq "T9 real qmd, lex leg on a fixture corpus: a search for claude -p returns the doc about -p, not the doc without it" "flag-doc.md" \
        "$(printf '%s\n' "$t9_out" | sed -n 's|.*qmd://t9/\([^ ,]*\).*|\1|p' | tr '\n' ' ' | sed 's/ $//')"
else
    echo "SKIP T9: no qmd on PATH"
fi

mkdir -p "$TMP/t11bin" "$TMP/t11cfg"
printf '%s\n' '#!/bin/sh' \
    'has_nr=0' \
    'for a in "$@"; do [ "$a" = "--no-rerank" ] && has_nr=1; done' \
    'if [ "$has_nr" -eq 0 ] && [ "${T11_FAIL_EMBED:-}" = "timeout" ]; then' \
    '  echo "QMD: embed failed (TimeoutError: request timed out)" >&2' \
    'elif [ "$has_nr" -eq 0 ] && [ "${T11_FAIL_EMBED:-}" = "status0" ]; then' \
    '  echo "embed: request failed status=0" >&2' \
    'fi' \
    'printf "%s|" "$@"' >"$TMP/t11bin/qmd"
chmod +x "$TMP/t11bin/qmd"
T11_CB="$TMP/t11-circuit"
rm -f "$T11_CB"
t11() {
    env -u QMD_EMBED_MODEL -u QMD_RERANK_MODEL -u QMD_GENERATE_MODEL \
        PATH="$TMP/t11bin:$PATH" BUN_INSTALL="$TMP/bun" QMD_CONFIG_DIR="$TMP/t11cfg" QMD_EMBED_CIRCUIT_FILE="$T11_CB" \
        QMD_VOCAB_EXPAND="${QMD_VOCAB_EXPAND:-1}" \
        bash "$LIB_DIR/qmd-bounded.sh" "$@" </dev/null
}
t11a_out=$(T11_FAIL_EMBED=timeout QMD_EMBED_CIRCUIT_TTL=300 t11 query -c luna "prompt cache" 2>"$TMP/t11a.err")
assert_eq "T11a first embed failure runs full query and stamps circuit file" "query|-c|luna|prompt cache||yes" "$t11a_out|$([ -s "$T11_CB" ] && echo yes || echo no)"
t11b_out=$(T11_FAIL_EMBED=timeout QMD_EMBED_CIRCUIT_TTL=300 t11 query -c luna "prompt cache" 2>"$TMP/t11b.err")
case "$(cat "$TMP/t11b.err")" in
    *"qmd-bounded: embed circuit open ("*"s < 300s) - running lex-only (--no-rerank)"*) t11b_note=yes ;;
    *) t11b_note="no:$(cat "$TMP/t11b.err")" ;;
esac
assert_eq "T11b open circuit skips embed with --no-rerank lex-only doc and stderr note" "query|-c|luna|--no-rerank|--|lex: prompt cache||yes" "$t11b_out|$t11b_note"
t11c_out=$(QMD_EMBED_CIRCUIT_TTL=300 t11 query -c himmel "the chief" 2>/dev/null)
assert_eq "T11c open circuit expands fleet aliases as lex-only without vec leg" "query|-c|himmel|--no-rerank|--|lex: chief
lex: console|" "$t11c_out"
t11f_out=$(QMD_VOCAB_EXPAND=0 QMD_EMBED_CIRCUIT_TTL=0300 t11 query -c luna "claude -p mode" 2>"$TMP/t11f.err")
assert_eq "T11f open circuit with QMD_VOCAB_EXPAND=0 and leading-zero TTL still emits lex-only doc" 'query|-c|luna|--no-rerank|--|lex: claude "-p" mode|' "$t11f_out"
t11g_out=$(QMD_VOCAB_EXPAND=0 QMD_EMBED_CIRCUIT_TTL=300 t11 query -c luna 'claude "print mode" -p -"term"' 2>/dev/null)
assert_eq "T11g open circuit without python quotes a dash word outside a phrase, keeps the phrase and a -\"term\" exclusion" 'query|-c|luna|--no-rerank|--|lex: claude "print mode" "-p" -"term"|' "$t11g_out"
t11h_out="$(QMD_VOCAB_EXPAND=0 QMD_EMBED_CIRCUIT_TTL=300 t11 query -c luna 'vec: 5" disk' 2>/dev/null)$(QMD_VOCAB_EXPAND=0 QMD_EMBED_CIRCUIT_TTL=300 t11 query -c luna '5" disk' 2>/dev/null)$(QMD_VOCAB_EXPAND=1 QMD_EMBED_CIRCUIT_TTL=300 t11 query -c luna 'vec: 5" disk' 2>/dev/null)"
assert_eq "T11h open circuit drops an unmatched quote into a lex doc, never a semantic query" 'query|-c|luna|--no-rerank|--|lex: 5 disk|query|-c|luna|--no-rerank|--|lex: 5 disk|query|-c|luna|--no-rerank|--|lex: 5 disk|' "$t11h_out"
t11d_out=$(QMD_EMBED_CIRCUIT_TTL=0 t11 query -c luna "prompt cache" 2>"$TMP/t11d.err")
assert_eq "T11d TTL=0 disables circuit breaker" "query|-c|luna|prompt cache||" "$t11d_out|$(cat "$TMP/t11d.err")"
printf '000%s\n' "$(( $(date +%s) - 400 ))" >"$T11_CB"
t11e_out=$(T11_FAIL_EMBED=status0 QMD_EMBED_CIRCUIT_TTL=300 t11 query -c luna "prompt cache" 2>"$TMP/t11e.err")
t11e_age=$(( $(date +%s) - 10#$(cat "$T11_CB") ))
assert_eq "T11e expired TTL probes full embed again and status=0 re-trips stamp" "query|-c|luna|prompt cache||yes" "$t11e_out|$([ "$t11e_age" -lt 10 ] && echo yes || echo "no:$t11e_age")"

if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
fi
echo "$FAILED FAILED"
exit 1
