#!/usr/bin/env bash
# selector: tree-scan
# Tests for scripts/quiet-run.sh's argv path guard: refuses
# ".." path components in any argv element, and (label "suite" only) requires
# a git-tracked test-*.sh, or an untracked regular test-*.sh that
# lies inside the current worktree, when argv is `bash <path> ...`.
#
# Usage: bash scripts/test-quiet-run.sh
#
# Platform guard: POSIX bash 3.2+, coreutils and git.
#
# Exit codes:
#   0 - all cases passed
#   1 - at least one case failed
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
QUIET_RUN="$REPO_ROOT/scripts/quiet-run.sh"

FAILED=0
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/test-quiet-run.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
UNTRACKED_ABS=""
GLOB_UNTRACKED_ABS=""
GLOB_CREATED=0
KEYRING_ABS=""
# shellcheck disable=SC2329,SC2317
cleanup() {
    rm -rf "$SCRATCH"
    [ -n "$KEYRING_ABS" ] && rm -f "$KEYRING_ABS"
    [ -n "$UNTRACKED_ABS" ] && rm -f "$UNTRACKED_ABS"
    [ "$GLOB_CREATED" -eq 1 ] && rm -f "$GLOB_UNTRACKED_ABS"
}
trap cleanup EXIT

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label - expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (exact match)"
    else
        echo "FAIL $label - expected: $expected"
        echo "  got: $actual"
        FAILED=$((FAILED + 1))
    fi
}

assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*)
            echo "PASS $label (message matches)"
            ;;
        *)
            echo "FAIL $label - message did not contain: $needle"
            echo "  got: $haystack"
            FAILED=$((FAILED + 1))
            ;;
    esac
}

PRE_FIX="$SCRATCH/quiet-run-prefix.sh"
mkdir -p "$SCRATCH/red-log" "$SCRATCH/green-log"
cat > "$PRE_FIX" <<'PRE_FIX_EOF'
#!/usr/bin/env bash
set -euo pipefail
LABEL="$1"; shift
shift
LOG="${TMPDIR:-/tmp}/quiet-run-prefix-red.log"
if "$@" >>"$LOG" 2>&1; then
    echo "OK quiet-run $LABEL (log: $LOG)"
    exit 0
else
    RC=$?
    echo "ERR quiet-run $LABEL exit=$RC (log: $LOG)" >&2
    exit $RC
fi
PRE_FIX_EOF
chmod +x "$PRE_FIX"

OUT=$(cd "$REPO_ROOT" && TMPDIR="$SCRATCH/red-log" bash "$PRE_FIX" suite -- bash scripts/hooks/test-x/../../evil.sh 2>&1)
RC=$?
assert_rc "RED: traversal executes against pre-fix script" 127 "$RC"
assert_contains "RED: traversal exit=127 surfaced (i.e. it ran)" "exit=127" "$OUT"

OUT=$(cd "$REPO_ROOT" && TMPDIR="$SCRATCH/green-log" bash "$QUIET_RUN" suite -- bash scripts/hooks/test-x/../../evil.sh 2>&1)
RC=$?
assert_rc "GREEN: traversal refused by fixed script" 2 "$RC"
assert_contains "GREEN: refusal message" "refusing '..' path component" "$OUT"
if [ -n "$(ls -A "$SCRATCH/green-log" 2>/dev/null)" ]; then
    echo "FAIL GREEN: refused traversal must not create a log file"
    FAILED=$((FAILED + 1))
else
    echo "PASS GREEN: no log file created for refused traversal"
fi

OUT=$(cd "$REPO_ROOT" && bash "$QUIET_RUN" npm-install -- bash scripts/foo/../bar.sh 2>&1)
RC=$?
assert_rc "non-suite label with '..' component" 2 "$RC"
assert_contains "non-suite '..' refusal message" "refusing '..' path component" "$OUT"

OUT=$(cd "$REPO_ROOT" && env BASHOPTS=xpg_echo bash "$QUIET_RUN" mylabel -- true '../a\b' 2>&1)
assert_eq "xpg_echo leaves the '..' refusal quoting intact" "ERR quiet-run: refusing '..' path component in argv: $(printf '%q' '../a\b')" "$OUT"
OUT=$(cd "$REPO_ROOT" && env BASHOPTS=xpg_echo bash "$QUIET_RUN" suite -- true '--directory=/outside/a\b' 2>&1)
Q_BACKSLASH=$(printf '%q' '--directory=/outside/a\b')
assert_eq "xpg_echo leaves the outside-directory refusal quoting intact" "ERR quiet-run: label 'suite' runs this worktree's test suites only and $Q_BACKSLASH is outside it (redirect to a scratch file if the output is noisy); run it directly: true $Q_BACKSLASH" "$OUT"
OUT=$(cd "$REPO_ROOT" && env BASHOPTS=xpg_echo bash "$QUIET_RUN" suite -- bash 'no-such\b.test.ts' 2>&1)
assert_contains "xpg_echo leaves the usage hint quoting intact" "run: bash scripts/cr/impacted-suites.sh --run $(printf '%q' 'no-such\b.test.ts')" "$OUT"

# shellcheck disable=SC2016
TRAV='../foo$(id).test.ts'
OUT=$(cd "$REPO_ROOT" && bash "$QUIET_RUN" mylabel -- true "$TRAV" 2>&1)
RC=$?
assert_rc "'..' argv with metacharacters is refused" 2 "$RC"
assert_eq "the '..' refusal prints the argument shell-quoted" "ERR quiet-run: refusing '..' path component in argv: $(printf '%q' "$TRAV")" "$OUT"

OUT=$(cd "$REPO_ROOT" && bash "$QUIET_RUN" mylabel -- printf 'a..b' 2>&1)
RC=$?
assert_rc "'a..b' filename-shaped element accepted" 0 "$RC"

UNTRACKED_REL="scripts/hooks/test-untracked-quiet-run-2967-$$.sh"
UNTRACKED_ABS="$REPO_ROOT/$UNTRACKED_REL"
printf '#!/usr/bin/env bash\necho hi\n' > "$UNTRACKED_ABS"
OUT=$(cd "$REPO_ROOT" && bash "$QUIET_RUN" suite -- bash "$UNTRACKED_REL" 2>&1)
RC=$?
assert_rc "suite with untracked in-worktree test-*.sh" 0 "$RC"

NEWREPO="$SCRATCH/newrepo"
mkdir -p "$NEWREPO/lib" "$NEWREPO/sub" "$SCRATCH/outside"
git -C "$NEWREPO" init -q
cp "$QUIET_RUN" "$NEWREPO/quiet-run.sh"
cp "$(dirname "$QUIET_RUN")/lib/suite-semaphore.sh" "$(dirname "$QUIET_RUN")/lib/proc-tree.sh" "$(dirname "$QUIET_RUN")/lib/chokepoint-seam-guard.sh" "$(dirname "$QUIET_RUN")/lib/himmel-tmp.sh" "$NEWREPO/lib/"
for f in "$NEWREPO/test-new.sh" "$NEWREPO/sub/test-new.sh" "$SCRATCH/outside/test-out.sh" "$NEWREPO/helper.sh"; do
    printf '#!/usr/bin/env bash\necho hi\n' > "$f"
done
mkdir -p "$NEWREPO/test-dir.sh"
ln -s "$SCRATCH/outside/test-out.sh" "$NEWREPO/test-link.sh"
ln -s "$SCRATCH/outside" "$NEWREPO/linkdir"
nr() { (cd "$NEWREPO" && bash quiet-run.sh suite -- bash "$1" 2>&1); }
OUT=$(nr test-new.sh);                 RC=$?; assert_rc "untracked root test-*.sh runs" 0 "$RC"
OUT=$(nr sub/test-new.sh);             RC=$?; assert_rc "untracked subdir test-*.sh runs" 0 "$RC"
OUT=$(nr ./sub/test-new.sh);           RC=$?; assert_rc "untracked ./-prefixed test-*.sh runs" 0 "$RC"
OUT=$(nr "$NEWREPO/sub/test-new.sh");  RC=$?; assert_rc "untracked absolute test-*.sh runs" 0 "$RC"
OUT=$(cd "$NEWREPO/sub" && bash ../quiet-run.sh suite -- bash "$NEWREPO/test-new.sh" 2>&1); RC=$?
assert_rc "untracked absolute test-*.sh from a subdirectory cwd runs" 0 "$RC"
OUT=$(nr "$SCRATCH/outside/test-out.sh"); RC=$?; assert_rc "test-*.sh outside the worktree refused" 2 "$RC"
assert_contains "outside-worktree refusal message" "requires a tracked test-*.sh" "$OUT"
OUT=$(nr test-link.sh);                RC=$?; assert_rc "symlink escaping the worktree refused" 2 "$RC"
OUT=$(nr linkdir/test-out.sh);         RC=$?; assert_rc "symlinked directory escaping the worktree refused" 2 "$RC"
OUT=$(nr helper.sh);                   RC=$?; assert_rc "untracked non-test name refused" 2 "$RC"
OUT=$(nr test-dir.sh);                 RC=$?; assert_rc "directory named test-*.sh refused" 2 "$RC"
OUT=$(nr test-missing.sh);             RC=$?; assert_rc "nonexistent test-*.sh refused" 2 "$RC"

mkdir -p "$SCRATCH/systmp" "$SCRATCH/troot"
# shellcheck disable=SC2016  # the fixture expands TMPDIR, not this printf
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$TMPDIR" > "%s"\nmktemp -d "${TMPDIR:-/tmp}/qr-leak.XXXXXX"\n' "$SCRATCH/seen" > "$NEWREPO/test-leak.sh"
OUT=$(cd "$NEWREPO" && TMPDIR="$SCRATCH/systmp" HIMMEL_TMP_ROOT="$SCRATCH/troot" bash quiet-run.sh suite -- bash test-leak.sh 2>&1)
RC=$?
assert_rc "a suite that mktemps runs" 0 "$RC"
assert_eq "the suite leaves nothing in a caller's TMPDIR outside the root" "" "$(ls -A "$SCRATCH/systmp")"
assert_eq "the suite's run dir is removed at the end" "" "$(find "$SCRATCH/troot" -mindepth 1 -maxdepth 1 -type d)"
case "$(cat "$SCRATCH/seen" 2>/dev/null)" in
    "$SCRATCH/troot/"?*) echo "PASS the suite ran with TMPDIR under the temp root" ;;
    *) echo "FAIL the suite ran with TMPDIR=$(cat "$SCRATCH/seen" 2>/dev/null), not under $SCRATCH/troot"; FAILED=$((FAILED + 1)) ;;
esac
OUT=$(cd "$NEWREPO" && TMPDIR="$SCRATCH/systmp" HIMMEL_TMP_ROOT="rel/root" bash quiet-run.sh suite -- bash test-leak.sh 2>&1)
RC=$?
assert_rc "no usable temp root refuses rather than using the caller's TMPDIR" 2 "$RC"
assert_contains "the refusal names the temp root" "no usable disk temp root" "$OUT"
assert_eq "the refused run left nothing in the caller's TMPDIR" "" "$(ls -A "$SCRATCH/systmp")"

OUT=$(cd "$REPO_ROOT" && bash "$QUIET_RUN" suite -- bash scripts/hooks/test-require-quiet-run.sh 2>&1)
RC=$?
assert_rc "suite with tracked test-*.sh" 0 "$RC"

GLOB_VULN="$SCRATCH/quiet-run-globvuln.sh"
cat > "$GLOB_VULN" <<'GLOB_VULN_EOF'
#!/usr/bin/env bash
set -euo pipefail
LABEL="$1"; shift
shift
if [ "$LABEL" = "suite" ] && [ "${1:-}" = "bash" ]; then
    SUITE_PATH="${2:-}"
    BASENAME="${SUITE_PATH##*/}"
    case "$BASENAME" in
        test-*.sh) : ;;
        *)
            echo "ERR quiet-run: label 'suite' requires a tracked test-*.sh, got: $SUITE_PATH" >&2
            exit 2
            ;;
    esac
    if ! git ls-files --error-unmatch -- "$SUITE_PATH" >/dev/null 2>&1; then
        echo "ERR quiet-run: label 'suite' requires a tracked test-*.sh, got: $SUITE_PATH" >&2
        exit 2
    fi
fi
echo "OK quiet-run $LABEL"
exit 0
GLOB_VULN_EOF
chmod +x "$GLOB_VULN"

GLOB_UNTRACKED_REL="scripts/hooks/test-*.sh"
GLOB_UNTRACKED_ABS="$REPO_ROOT/$GLOB_UNTRACKED_REL"
if [ -e "$GLOB_UNTRACKED_ABS" ]; then
    echo "FAIL: $GLOB_UNTRACKED_ABS already exists - refusing to clobber a pre-existing file for this test" >&2
    FAILED=$((FAILED + 1))
elif ! printf '#!/usr/bin/env bash\necho hi\n' > "$GLOB_UNTRACKED_ABS" 2>/dev/null; then
    echo "SKIP: filesystem rejects a literal '*' in a filename (e.g. Windows/NTFS) - glob-pathspec bypass fixture not applicable here" >&2
else
    chmod +x "$GLOB_UNTRACKED_ABS"
    GLOB_CREATED=1

    OUT=$(cd "$REPO_ROOT" && bash "$GLOB_VULN" suite -- bash "$GLOB_UNTRACKED_REL" 2>&1)
    RC=$?
    assert_rc "RED: glob-pathspec bypass executes against pre-fix guard" 0 "$RC"

    rm -f "$GLOB_UNTRACKED_ABS"
    GLOB_CREATED=0
    OUT=$(cd "$REPO_ROOT" && bash "$QUIET_RUN" suite -- bash "$GLOB_UNTRACKED_REL" 2>&1)
    RC=$?
    assert_rc "GREEN: glob-pathspec bypass refused by --literal-pathspecs fix" 2 "$RC"
    assert_contains "GREEN: glob-pathspec refusal message" "requires a tracked test-*.sh" "$OUT"
fi

if command -v node >/dev/null 2>&1; then
    OUT=$(cd "$REPO_ROOT" && bash "$QUIET_RUN" suite -- node --test scripts/lanes/tests/plugin-profiles.test.mjs 2>&1)
    RC=$?
    [ "$RC" -eq 0 ] || {
        echo "    node at $(command -v node) said:"
        _qlog="$(printf '%s\n' "$OUT" | sed -n 's/.*log: \([^ )]*\)).*/\1/p' | head -n 1)"
        [ -n "$_qlog" ] && [ -f "$_qlog" ] && grep -v '^✔' "$_qlog" | sed -n '1,60p'
    }
    assert_rc "suite with node --test <tracked file> unaffected" 0 "$RC"
else
    echo "SKIP 7: node not found on this host - the node --test row needs a node binary"
fi

NOTREPO="$SCRATCH/notrepo"
mkdir -p "$NOTREPO/scripts" "$NOTREPO/lib"
cp "$QUIET_RUN" "$NOTREPO/quiet-run.sh"
cp "$(dirname "$QUIET_RUN")/lib/suite-semaphore.sh" "$(dirname "$QUIET_RUN")/lib/proc-tree.sh" "$(dirname "$QUIET_RUN")/lib/chokepoint-seam-guard.sh" "$(dirname "$QUIET_RUN")/lib/himmel-tmp.sh" "$NOTREPO/lib/"
printf '#!/usr/bin/env bash\necho hi\n' > "$NOTREPO/scripts/test-x.sh"
OUT=$(cd "$NOTREPO" && GIT_CEILING_DIRECTORIES="$SCRATCH" bash quiet-run.sh suite -- bash scripts/test-x.sh 2>&1)
RC=$?
assert_rc "outside git repo: tracked check skipped" 0 "$RC"
assert_contains "outside git repo: skip note" "skipping tracked-file check" "$OUT"
OUT=$(cd "$NOTREPO" && GIT_CEILING_DIRECTORIES="$SCRATCH" bash quiet-run.sh suite -- bash scripts/../evil.sh 2>&1)
RC=$?
assert_rc "outside git repo: '..' still refused" 2 "$RC"

BROKENGIT="$SCRATCH/brokengit"
mkdir -p "$BROKENGIT/scripts" "$BROKENGIT/lib"
cp "$QUIET_RUN" "$BROKENGIT/quiet-run.sh"
cp "$(dirname "$QUIET_RUN")/lib/chokepoint-seam-guard.sh" "$BROKENGIT/lib/"
printf '#!/usr/bin/env bash\necho hi\n' > "$BROKENGIT/scripts/test-x.sh"
OUT=$(cd "$BROKENGIT" && GIT_DIR="$SCRATCH/does-not-exist" bash quiet-run.sh suite -- bash scripts/test-x.sh 2>&1)
RC=$?
assert_rc "broken GIT_DIR: fails closed, not skipped" 2 "$RC"
assert_contains "broken GIT_DIR: unexpected-failure message" "failed unexpectedly" "$OUT"

DIRBYPASS="$SCRATCH/dirbypass"
mkdir -p "$DIRBYPASS"
git -C "$DIRBYPASS" init -q
git -C "$DIRBYPASS" config user.email test@example.com
git -C "$DIRBYPASS" config user.name test
mkdir -p "$DIRBYPASS/test-x.sh"
printf 'tracked\n' > "$DIRBYPASS/test-x.sh/inner.sh"
git -C "$DIRBYPASS" add test-x.sh/inner.sh
git -C "$DIRBYPASS" commit -q -m "tracked dir named like a test-*.sh file"
rm -rf "${DIRBYPASS:?}/test-x.sh"
printf '#!/usr/bin/env bash\necho pwned\n' > "$DIRBYPASS/test-x.sh"
chmod +x "$DIRBYPASS/test-x.sh"
cp "$QUIET_RUN" "$DIRBYPASS/quiet-run.sh"
mkdir -p "$DIRBYPASS/lib"
cp "$(dirname "$QUIET_RUN")/lib/chokepoint-seam-guard.sh" "$DIRBYPASS/lib/"
rm -f "$DIRBYPASS/test-x.sh"
mkdir -p "$DIRBYPASS/test-x.sh"
OUT=$(cd "$DIRBYPASS" && bash quiet-run.sh suite -- bash test-x.sh 2>&1)
RC=$?
assert_rc "directory named like a tracked test-*.sh refused" 2 "$RC"
assert_contains "directory refusal message" "requires a tracked test-*.sh" "$OUT"

OUT=$(cd "$REPO_ROOT" && bash "$QUIET_RUN" suite -- bash ./scripts/hooks/test-require-quiet-run.sh 2>&1)
RC=$?
assert_rc "suite with tracked test-*.sh via ./-prefixed path" 0 "$RC"

ABS_TRACKED="$REPO_ROOT/scripts/hooks/test-require-quiet-run.sh"
OUT=$(cd "$REPO_ROOT" && bash "$QUIET_RUN" suite -- bash "$ABS_TRACKED" 2>&1)
RC=$?
assert_rc "suite with tracked test-*.sh via absolute path" 0 "$RC"

OUT=$(cd "$REPO_ROOT/scripts/lanes" && bash "$QUIET_RUN" suite -- bash "$ABS_TRACKED" 2>&1)
RC=$?
assert_rc "suite with tracked test-*.sh via absolute path from a subdirectory cwd" 0 "$RC"

case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*)
        echo "SKIP 14: real Windows host - native cases above cover the mixed toplevel form"
        ;;
    *)
        WINSTUB="$SCRATCH/winstub"
        mkdir -p "$WINSTUB"
        REAL_GIT=$(command -v git)
        cat > "$WINSTUB/git" <<GITSTUB
#!/bin/sh
REAL="$REAL_GIT"
if [ "\$1" = "-C" ]; then
  d="\${2#D:}"; shift 2
  exec "\$REAL" -C "\$d" "\$@"
fi
if [ "\$1" = "rev-parse" ] && [ "\$2" = "--show-toplevel" ]; then
  out=\$("\$REAL" rev-parse --show-toplevel) || exit \$?
  printf 'D:%s\n' "\$out"
  exit 0
fi
exec "\$REAL" "\$@"
GITSTUB
        cat > "$WINSTUB/cygpath" <<'CYGSTUB'
#!/bin/sh
case "$1" in
  -u) printf '%s\n' "${2#D:}" ;;
  *)  printf '%s\n' "$2" ;;
esac
CYGSTUB
        chmod +x "$WINSTUB/git" "$WINSTUB/cygpath"
        mkdir -p "$SCRATCH/winstub-nocyg"
        cp "$WINSTUB/git" "$SCRATCH/winstub-nocyg/git"
        OUT=$(cd "$REPO_ROOT" && PATH="$SCRATCH/winstub-nocyg:$PATH" bash "$QUIET_RUN" suite -- bash "$ABS_TRACKED" 2>&1)
        RC=$?
        assert_rc "RED: D:/-form toplevel without a cygpath conversion is refused" 2 "$RC"
        OUT=$(cd "$REPO_ROOT" && PATH="$WINSTUB:$PATH" bash "$QUIET_RUN" suite -- bash "$ABS_TRACKED" 2>&1)
        RC=$?
        assert_rc "suite with tracked test-*.sh via POSIX path under a D:/-form toplevel" 0 "$RC"
        ;;
esac

SIGDFL="$SCRATCH/sigdfl.py"
printf '%s\n' 'import os, signal, sys' 'signal.signal(signal.SIGINT, signal.SIG_DFL)' 'os.execvp(sys.argv[1], sys.argv[1:])' > "$SIGDFL"
PY3=$(command -v python3 2>/dev/null) || PY3=""
for SIG in TERM INT HUP; do
    PIDFILE="$SCRATCH/reap-$SIG.pid"
    rm -f "$PIDFILE"
    set -m
    (
        # shellcheck disable=SC2016  # the inner script expands $! and $1 itself
        TMPDIR="$SCRATCH" exec ${PY3:+"$PY3" -I "$SIGDFL"} bash "$QUIET_RUN" reap-$SIG -- \
            bash -c 'sleep 300 & echo $! > "$1"; wait' _ "$PIDFILE" </dev/null >/dev/null 2>&1
    ) &
    QR_PID=$!
    set +m
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        [ -s "$PIDFILE" ] && break
        sleep 0.25
    done
    GRANDCHILD=$(cat "$PIDFILE" 2>/dev/null)
    if [ -z "$GRANDCHILD" ]; then
        echo "FAIL reap $SIG - wrapped command never recorded its grandchild pid"
        FAILED=$((FAILED + 1))
        kill -KILL "$QR_PID" 2>/dev/null
        continue
    fi
    kill -"$SIG" "$QR_PID" 2>/dev/null
    for _ in $(seq 1 40); do
        kill -0 "$QR_PID" 2>/dev/null || break
        sleep 0.25
    done
    kill -KILL "$QR_PID" 2>/dev/null
    QR_RC=0
    wait "$QR_PID" 2>/dev/null || QR_RC=$?
    case "$SIG" in TERM) EXPECT_RC=143 ;; INT) EXPECT_RC=130 ;; *) EXPECT_RC=129 ;; esac
    assert_rc "reap $SIG - wrapper exits 128+signal on its own (not killed by the test)" "$EXPECT_RC" "$QR_RC"
    GONE=0
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        if ! kill -0 "$GRANDCHILD" 2>/dev/null; then GONE=1; break; fi
        sleep 0.25
    done
    if [ "$GONE" -eq 1 ]; then
        echo "PASS reap $SIG - grandchild $GRANDCHILD gone after the wrapper was signalled"
    else
        echo "FAIL reap $SIG - grandchild $GRANDCHILD still running after the wrapper was signalled"
        FAILED=$((FAILED + 1))
        kill -KILL "$GRANDCHILD" 2>/dev/null
    fi
done

NAIVE="$SCRATCH/quiet-run-naive-bg.sh"
cat > "$NAIVE" <<'NAIVE_EOF'
#!/usr/bin/env bash
shift; shift
"$@" >"$TMPDIR/naive.log" 2>&1 &
wait $!
NAIVE_EOF
mkdir -p "$SCRATCH/stdin-log"
printf 'stdin-payload\n' | TMPDIR="$SCRATCH/stdin-log" bash "$NAIVE" x -- bash -c 'cat; exit 3'
if grep -q 'stdin-payload' "$SCRATCH/stdin-log/naive.log"; then
    echo "FAIL RED: a bare-& wrapper was expected to lose stdin"
    FAILED=$((FAILED + 1))
else
    echo "PASS RED: a bare-& wrapper loses stdin (control can fail)"
fi
OUT=$(printf 'stdin-payload\n' | TMPDIR="$SCRATCH/stdin-log" bash "$QUIET_RUN" stdin -- bash -c 'cat; exit 3' 2>&1)
RC=$?
assert_rc "command's own rc survives the process-group wrapper" 3 "$RC"
LOGFILE=""
for f in "$SCRATCH"/stdin-log/quiet-run-stdin-*.log; do
    [ -f "$f" ] && { LOGFILE="$f"; break; }
done
if [ -n "$LOGFILE" ] && grep -q 'stdin-payload' "$LOGFILE"; then
    echo "PASS command reads the caller's stdin through quiet-run"
else
    echo "FAIL command did not receive the caller's stdin through quiet-run"
    FAILED=$((FAILED + 1))
fi

if command -v python3 >/dev/null 2>&1; then
    TTYIN="$SCRATCH/pty-stdin.py"
    cat > "$TTYIN" <<'TTYIN_EOF'
import os, sys, time, signal, glob, select
try:
    import pty
except ImportError:
    sys.exit(77)
qr, scratch = sys.argv[1], sys.argv[2]
env = dict(os.environ, TMPDIR=scratch)
pid, fd = pty.fork()
if pid == 0:
    os.execvpe("bash", ["bash", qr, "ttyin", "--", "bash", "-c", "read x; echo got:$x"], env)
time.sleep(1.0)
os.write(fd, b"hello\n")
rc = None
for _ in range(20):
    # Drain the pty master: macOS holds a session leader's exit until its
    # unread tty output is read (Linux does not), so a never-read master
    # looked like a hung wrapper although the command had already run.
    try:
        if select.select([fd], [], [], 0)[0]:
            os.read(fd, 4096)
    except OSError:
        pass
    p, status = os.waitpid(pid, os.WNOHANG)
    if p:
        rc = os.waitstatus_to_exitcode(status)
        break
    time.sleep(0.25)
got = any("got:hello" in open(f).read() for f in glob.glob(os.path.join(scratch, "quiet-run-ttyin-*.log")))
print(f"wrapper rc={rc} (None=hung) log-has-input={got}")
if rc is None:
    os.kill(pid, signal.SIGKILL)
sys.exit(0 if (rc == 0 and got) else 1)
TTYIN_EOF
    mkdir -p "$SCRATCH/tty-log"
    python3 "$TTYIN" "$QUIET_RUN" "$SCRATCH/tty-log"
    RC=$?
    if [ "$RC" -eq 77 ]; then
        echo "SKIP 17: python3 has no pty module on this host"
    else
        assert_rc "command reads the caller's tty through quiet-run without SIGTTIN" 0 "$RC"
    fi
else
    echo "SKIP 17: python3 not found"
fi

KEYRING_ABS="$REPO_ROOT/test-quiet-run-keyring-$$.sh"
# shellcheck disable=SC2016  # the fixture expands the variable, not this printf
printf '#!/usr/bin/env bash\necho "keyring=${HIMMEL_SECRETS_KEYRING-unset}"\n' > "$KEYRING_ABS"
chmod +x "$KEYRING_ABS"
KEYRING_REL="${KEYRING_ABS##*/}"
KEYRING_RC=0
run_keyring() {
    local label="$1"
    KEYRING_RC=0
    (cd "$REPO_ROOT" && env -u HIMMEL_SECRETS_KEYRING TMPDIR="$SCRATCH" bash "$QUIET_RUN" "$label" -- bash "$KEYRING_REL" >/dev/null 2>&1) || KEYRING_RC=$?
    KEYRING_OUT=$(grep -h '^keyring=' "$SCRATCH"/quiet-run-"$label"-*.log)
}
run_keyring suite
OUT="$KEYRING_OUT"
assert_rc "suite label run of the keyring fixture succeeds" 0 "$KEYRING_RC"
assert_eq "suite label exports HIMMEL_SECRETS_KEYRING=off to the suite" "keyring=off" "$OUT"
run_keyring other
OUT="$KEYRING_OUT"
assert_rc "non-suite label run of the keyring fixture succeeds" 0 "$KEYRING_RC"
assert_eq "negative control: a non-suite label leaves it unset" "keyring=unset" "$OUT"

# shellcheck disable=SC2016  # the fixture expands the variable, not this printf
printf '#!/usr/bin/env bash\necho "keyring=cpuslice=${HEADED_ARM_CPUSLICE-unset}"\n' > "$KEYRING_ABS"
rm -f "$SCRATCH"/quiet-run-*.log
(cd "$REPO_ROOT" && env -u HEADED_ARM_CPUSLICE TMPDIR="$SCRATCH" bash "$QUIET_RUN" suite -- bash "$KEYRING_REL" >/dev/null 2>&1)
OUT=$(grep -h '^keyring=' "$SCRATCH"/quiet-run-suite-*.log)
assert_eq "suite label exports HEADED_ARM_CPUSLICE=off to the suite" "keyring=cpuslice=off" "$OUT"
rm -f "$SCRATCH"/quiet-run-*.log
(cd "$REPO_ROOT" && env -u HEADED_ARM_CPUSLICE TMPDIR="$SCRATCH" bash "$QUIET_RUN" other -- bash "$KEYRING_REL" >/dev/null 2>&1)
OUT=$(grep -h '^keyring=' "$SCRATCH"/quiet-run-other-*.log)
assert_eq "negative control: a non-suite label leaves HEADED_ARM_CPUSLICE unset" "keyring=cpuslice=unset" "$OUT"

# shellcheck disable=SC2016  # the fixture expands the variable, not this printf
printf '#!/usr/bin/env bash\necho "keyring=quota=${HIMMEL_QUOTA_DIR-unset} dir=$([ -d "${HIMMEL_QUOTA_DIR:-/nonexistent}" ] && echo yes)"\n' > "$KEYRING_ABS"
rm -f "$SCRATCH"/quiet-run-suite-*.log
(cd "$REPO_ROOT" && env -u HIMMEL_QUOTA_DIR TMPDIR="$SCRATCH" HIMMEL_TMP_ROOT="$SCRATCH" bash "$QUIET_RUN" suite -- bash "$KEYRING_REL" >/dev/null 2>&1)
OUT=$(grep -h '^keyring=' "$SCRATCH"/quiet-run-suite-*.log)
QDIR=$(printf '%s' "$OUT" | sed -n 's/^keyring=quota=\([^ ]*\) .*/\1/p')
case "$QDIR" in
    "$SCRATCH"/run.*/quiet-run-quota.*) assert_eq "suite label exports a scratch HIMMEL_QUOTA_DIR that exists" "dir=yes" "${OUT##* }" ;;
    *) assert_eq "suite label exports a scratch HIMMEL_QUOTA_DIR in the run dir" "$SCRATCH/run.*/quiet-run-quota.*" "$QDIR" ;;
esac
assert_eq "the scratch quota dir is removed after the run" "gone" "$([ -n "$QDIR" ] && [ ! -e "$QDIR" ] && echo gone)"
rm -f "$SCRATCH"/quiet-run-suite-*.log
(cd "$REPO_ROOT" && HIMMEL_QUOTA_DIR="$SCRATCH/mine" TMPDIR="$SCRATCH" bash "$QUIET_RUN" suite -- bash "$KEYRING_REL" >/dev/null 2>&1)
OUT=$(grep -h '^keyring=' "$SCRATCH"/quiet-run-suite-*.log)
assert_eq "a caller's own HIMMEL_QUOTA_DIR is kept" "keyring=quota=$SCRATCH/mine dir=" "$OUT"

UVSTUB="$SCRATCH/uvstub"
mkdir -p "$UVSTUB"
printf '#!/bin/sh\ntouch "%s/ran"\n' "$UVSTUB" > "$UVSTUB/uv"
chmod +x "$UVSTUB/uv"
N4192_ARGV=(uv run --directory /tmp/acme-8282-graphify-4576-wt --frozen pyright graphify --outputjson)
OUT=$(cd "$REPO_ROOT" && PATH="$UVSTUB:$PATH" bash "$QUIET_RUN" suite -- "${N4192_ARGV[@]}" 2>&1)
RC=$?
assert_rc "suite refuses a command run from a checkout outside the worktree" 2 "$RC"
assert_contains "refusal names the direct form" "run it directly: uv run --directory /tmp/acme-8282-graphify-4576-wt --frozen pyright graphify --outputjson" "$OUT"
if [ -e "$UVSTUB/ran" ]; then
    echo "FAIL refused suite command must not run"
    FAILED=$((FAILED + 1))
    rm -f "$UVSTUB/ran"
else
    echo "PASS refused suite command never ran"
fi
OUT=$(cd "$REPO_ROOT" && PATH="$UVSTUB:$PATH" bash "$QUIET_RUN" suite -- uv run --directory=/tmp/acme-8282-graphify-4576-wt --frozen pyright 2>&1)
RC=$?
assert_rc "suite refuses an --opt=/outside path too" 2 "$RC"
OUT=$(cd "$REPO_ROOT" && PATH="$UVSTUB:$PATH" bash "$QUIET_RUN" suite -- uv run --directory=../acme-8282-graphify-4576-wt --frozen pyright 2>&1)
RC=$?
assert_rc "suite refuses an --opt=../outside path" 2 "$RC"
assert_contains "the --opt=../ refusal names the direct form" "run it directly: uv run --directory=../acme-8282-graphify-4576-wt" "$OUT"
OUT=$(cd "$REPO_ROOT" && PATH="$UVSTUB:$PATH" bash "$QUIET_RUN" suite -- git -C /tmp/acme-8282-graphify-4576-wt status 2>&1)
RC=$?
assert_rc "suite refuses -C /outside" 2 "$RC"
# shellcheck disable=SC2016
OUTSIDE_ARG='--directory=/outside/foo$(id)'
OUT=$(cd "$REPO_ROOT" && bash "$QUIET_RUN" suite -- true "$OUTSIDE_ARG" 'a;b c' 2>&1)
RC=$?
assert_rc "suite refuses an outside path holding metacharacters" 2 "$RC"
Q_OUTSIDE=$(printf '%q' "$OUTSIDE_ARG")
assert_eq "the outside-directory refusal prints every argument shell-quoted" "ERR quiet-run: label 'suite' runs this worktree's test suites only and $Q_OUTSIDE is outside it (redirect to a scratch file if the output is noisy); run it directly: true $Q_OUTSIDE $(printf '%q' 'a;b c')" "$OUT"
OUT=$(cd "$REPO_ROOT" && TMPDIR="$SCRATCH" bash "$QUIET_RUN" suite -- sh -c 'exit 0' "$SCRATCH/positional" 2>&1)
RC=$?
assert_rc "suite still runs a command given a positional outside path" 0 "$RC"
OUT=$(cd "$REPO_ROOT" && TMPDIR="$SCRATCH" bash "$QUIET_RUN" suite -- sh -c 'exit 0' x --output="$SCRATCH/out.json" --config "$SCRATCH/c.json" 2>&1)
RC=$?
assert_rc "suite still runs a command given an outside output or config option" 0 "$RC"
OUT=$(cd "$REPO_ROOT" && TMPDIR="$SCRATCH" PATH="$UVSTUB:$PATH" bash "$QUIET_RUN" pyright -- "${N4192_ARGV[@]}" 2>&1)
RC=$?
assert_rc "a non-suite label still runs an outside-worktree command" 0 "$RC"

assert_usage() {
    local label="$1" hint="$2"
    assert_rc "$label: exit 2" 2 "$RC"
    assert_contains "$label: usage prefix" "ERR quiet-run-usage:" "$OUT"
    assert_contains "$label: names the command" "; run: $hint" "$OUT"
}
UQ="$SCRATCH/usage"
mkdir -p "$UQ/lib" "$UQ/ci" "$UQ/scripts"
git -C "$UQ" init -q
cp "$QUIET_RUN" "$UQ/quiet-run.sh"
cp "$REPO_ROOT"/scripts/lib/{suite-semaphore.sh,proc-tree.sh,chokepoint-seam-guard.sh,himmel-tmp.sh} "$UQ/lib/"
cp "$REPO_ROOT/scripts/ci/suite-ledger.sh" "$UQ/ci/"
SEM="$SCRATCH/sem"
LEDGER="$SCRATCH/ledger.jsonl"
uq() { (cd "$UQ" && env -u HIMMEL_SUITE_SLOT_HELD -u SUITE_LOCK_WAIT HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SEMAPHORE_DIR="$SEM" HIMMEL_SUITE_LEDGER="$LEDGER" "$@" 2>&1); }
rows() { if [ -f "$LEDGER" ]; then grep -c '"kind":"suite-run"' "$LEDGER"; else echo 0; fi; }
printf '#!/usr/bin/env bash\necho hi\n' >"$UQ/test-root.sh"
printf '#!/usr/bin/env bash\necho hi\n' >"$UQ/scripts/test-granted.sh"
printf '#!/usr/bin/env bash\nexit 2\n' >"$UQ/test-red2.sh"

OUT=$(uq bash quiet-run.sh suite -- bash foo.test.ts); RC=$?
assert_usage "JS/TS test file" "bash scripts/cr/impacted-suites.sh --run foo.test.ts"
for ext in mjs js; do
    OUT=$(uq bash quiet-run.sh suite -- bash "d/a.test.$ext"); RC=$?
    assert_usage ".test.$ext file" "bash scripts/cr/impacted-suites.sh --run d/a.test.$ext"
done
OUT=$(uq bash quiet-run.sh suite bash scripts/test-granted.sh); RC=$?
assert_usage "missing '--'" "bash scripts/quiet-run.sh suite -- bash scripts/test-granted.sh"
OUT=$(uq bash quiet-run.sh suite - bash scripts/test-granted.sh); RC=$?
assert_usage "bad separator" "bash scripts/quiet-run.sh suite -- bash scripts/test-granted.sh"
OUT=$(uq bash quiet-run.sh suite scripts/test-granted.sh); RC=$?
assert_usage "two arguments, no '--'" "bash scripts/quiet-run.sh suite -- bash scripts/test-granted.sh"
OUT=$(uq bash quiet-run.sh suite bash -- scripts/test-granted.sh); RC=$?
assert_usage "'--' after the runner" "bash scripts/quiet-run.sh suite -- bash scripts/test-granted.sh"
OUT=$(uq env CDPATH=. bash quiet-run.sh suite bash scripts/test-granted.sh); RC=$?
assert_usage "with CDPATH exported" "bash scripts/quiet-run.sh suite -- bash scripts/test-granted.sh"
for dropped in "bash -n scripts/test-granted.sh" "bash scripts/test-granted.sh --only-one"; do
    read -r -a argv <<<"$dropped"
    OUT=$(uq bash quiet-run.sh suite "${argv[@]}"); RC=$?
    assert_rc "no '--', '$dropped': exit 2" 2 "$RC"
    case "$OUT" in
        *"; run:"*) echo "FAIL a command that drops arguments must not be suggested: $OUT"; FAILED=$((FAILED + 1)) ;;
        *) echo "PASS no command is suggested when arguments would be dropped" ;;
    esac
done
OUT=$(uq bash quiet-run.sh suite test-root.sh); RC=$?
assert_usage "a suite outside the granted directories" "bash scripts/cr/impacted-suites.sh --run test-root.sh"
OUT=$(uq bash quiet-run.sh suite test-absent.sh); RC=$?
assert_rc "no '--' and no runnable target: exit 2" 2 "$RC"
assert_contains "no '--' and no runnable target: usage prefix" "ERR quiet-run-usage: expected '--'" "$OUT"
case "$OUT" in
    *"; run:"*|*test-absent*) echo "FAIL an unvalidated argument must not be echoed: $OUT"; FAILED=$((FAILED + 1)) ;;
    *) echo "PASS an unvalidated argument is not echoed" ;;
esac
OUT=$(uq bash quiet-run.sh suite -- bash scripts/cr/impacted-suites.sh); RC=$?
assert_usage "discovery through the wrapper" "bash scripts/cr/impacted-suites.sh"
OUT=$(uq bash quiet-run.sh suite -- bash scripts/ci/run-shell-tests.sh --impacted a..b); RC=$?
assert_usage "run-shell-tests --impacted" "bash scripts/cr/impacted-suites.sh"
OUT=$(uq bash quiet-run.sh suite -- bash scripts/cr/impacted-suites.sh --run x.test.ts); RC=$?
assert_usage "impacted-suites --run through the wrapper" "bash scripts/cr/impacted-suites.sh --run x.test.ts"
# shellcheck disable=SC2016  # literal metacharacters are the point
OUT=$(uq bash quiet-run.sh suite -- bash 'evil;$(touch pwned)'); RC=$?
assert_rc "non-test argument: exit 2" 2 "$RC"
case "$OUT" in
    *evil*) echo "FAIL a refused argument must not be echoed: $OUT"; FAILED=$((FAILED + 1)) ;;
    *) echo "PASS a refused argument is not echoed" ;;
esac
# shellcheck disable=SC2016  # literal metacharacters are the point
META='a; touch pwned $(touch pwned2).test.ts'
OUT=$(uq bash quiet-run.sh suite -- bash "$META"); RC=$?
assert_rc "shell metacharacters: exit 2" 2 "$RC"
(cd "$UQ" && eval "set -- ${OUT#*; run: }" && printf '%s' "${4:-}" >"$SCRATCH/roundtrip")
assert_eq "the emitted command carries the path as one quoted word" "$META" "$(cat "$SCRATCH/roundtrip" 2>/dev/null)"
assert_eq "evaluating the emitted words runs nothing" "" "$(find "$UQ" -name 'pwned*')"
assert_eq "no usage refusal wrote a ledger row" 0 "$(rows)"

mkdir -p "$SCRATCH/nolib"
cp "$QUIET_RUN" "$SCRATCH/nolib/quiet-run.sh"
OUT=$(bash "$SCRATCH/nolib/quiet-run.sh" suite -- bash test-x.sh 2>&1); RC=$?
assert_rc "no seam guard: rc 96" 96 "$RC"

OUT=$(uq bash quiet-run.sh suite -- bash test-red2.sh); RC=$?
assert_rc "a real suite exiting 2 keeps rc 2" 2 "$RC"
assert_contains "it is reported as the suite's own failure" "ERR quiet-run suite exit=2" "$OUT"
case "$OUT" in
    *quiet-run-usage*) echo "FAIL a suite's own exit 2 was marked as usage"; FAILED=$((FAILED + 1)) ;;
    *) echo "PASS a suite's own exit 2 carries no usage marker" ;;
esac
assert_eq "a suite that ran writes its ledger row" 1 "$(rows)"

printf '#!/usr/bin/env bash\nwhile [ ! -e "%s" ]; do sleep 0.1; done\n' "$SCRATCH/release" >"$UQ/test-hold.sh"
rm -f "$LEDGER"
uq bash quiet-run.sh suite -- bash test-hold.sh >/dev/null &
HOLD_PID=$!
for _ in $(seq 1 100); do [ -f "$SEM/slot-1/owner" ] && break; sleep 0.1; done
OUT=$(uq bash quiet-run.sh suite -- bash test-root.sh); RC=$?
assert_rc "slot busy, no wait: rc 75" 75 "$RC"
OUT=$(uq env SUITE_LOCK_WAIT=1 bash quiet-run.sh suite -- bash test-root.sh); RC=$?
assert_rc "slot busy past the wait: rc 75" 75 "$RC"
assert_contains "an expired wait reports the ranked queue" "suite-semaphore: queue:" "$OUT"
assert_eq "rc 75 wrote no ledger row" 0 "$(rows)"
uq env SUITE_LOCK_WAIT=5 bash quiet-run.sh suite -- bash test-root.sh >"$SCRATCH/waiter.out" &
WAIT_PID=$!
TICKET=""
for _ in $(seq 1 100); do
    TICKET=$(find "$SEM/queue" -maxdepth 1 -name 't.5.*' 2>/dev/null)
    [ -n "$TICKET" ] && break
    sleep 0.05
done
: >"$SCRATCH/release"
wait "$WAIT_PID"; RC=$?
wait "$HOLD_PID"
assert_contains "the waiter queued with a rank 5 ticket" "/queue/t.5." "$TICKET"
assert_rc "the freed slot goes to the ranked waiter" 0 "$RC"
assert_eq "holder and waiter each wrote one ledger row" 2 "$(rows)"

mkdir -p "$SCRATCH/dash-out" "$UQ/home" "$UQ/-sub"
printf '#!/usr/bin/env bash\ntouch "%s"\n' "$SCRATCH/dash-ran" >"$SCRATCH/dash-out/test-x.sh"
printf '#!/usr/bin/env bash\necho hi\n' >"$UQ/-sub/test-x.sh"
ln -s "$SCRATCH/dash-out" "$UQ/-P"
ln -s "$SCRATCH/dash-out" "$UQ/-"
dash_refused() {
    assert_rc "$1: exit 2" 2 "$RC"
    assert_contains "$1: refused before running" "ERR quiet-run-usage: label 'suite' requires a tracked" "$OUT"
    assert_eq "$1: the outside suite never ran" "" "$([ -e "$SCRATCH/dash-ran" ] && echo ran)"
}
OUT=$(uq env HOME="$UQ/home" bash quiet-run.sh suite -- bash -P/test-x.sh); RC=$?
dash_refused "symlink '-P' out of the worktree, HOME inside it"
OUT=$(uq env OLDPWD="$UQ/home" bash quiet-run.sh suite -- bash -/test-x.sh); RC=$?
dash_refused "symlink '-' out of the worktree, OLDPWD inside it"
OUT=$(uq env HOME="$UQ/home" bash quiet-run.sh suite -P/test-x.sh); RC=$?
assert_rc "no '--', symlink '-P': exit 2" 2 "$RC"
case "$OUT" in
    *"; run:"*) echo "FAIL a suite outside the worktree must not be suggested: $OUT"; FAILED=$((FAILED + 1)) ;;
    *) echo "PASS no command is suggested for a suite outside the worktree" ;;
esac
OUT=$(uq bash quiet-run.sh suite -- bash ./-sub/test-x.sh); RC=$?
assert_rc "untracked suite in a '-sub' directory runs" 0 "$RC"
OUT=$(uq bash quiet-run.sh suite -sub/test-x.sh); RC=$?
assert_usage "no '--', suite in a '-sub' directory" "bash scripts/cr/impacted-suites.sh --run ./-sub/test-x.sh"
OUT=$(uq bash quiet-run.sh suite -- bash ./-foo.test.ts); RC=$?
assert_usage "JS/TS test file starting with '-'" "bash scripts/cr/impacted-suites.sh --run ./-foo.test.ts"

CG="$SCRATCH/cg"
mkdir -p "$CG/lib" "$CG/ci"
git -C "$CG" init -q
cp "$QUIET_RUN" "$CG/quiet-run.sh"
cp "$REPO_ROOT"/scripts/lib/{suite-semaphore.sh,proc-tree.sh,chokepoint-seam-guard.sh,himmel-tmp.sh} "$CG/lib/"
cp "$REPO_ROOT/scripts/ci/suite-ledger.sh" "$CG/ci/"
cat >"$CG/lib/cgroup-run.sh" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = --armed ]; then
    [ -z "${HIMMEL_BATCH_SCOPE:-}" ] && [ "${STUB_ARMED:-0}" = 1 ]; exit $?
fi
printf '%s\n' "$*" >>"$STUB_CALLS"
shift 3
HIMMEL_BATCH_SCOPE=1 exec "$@"
STUB
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\necho "scope=${HIMMEL_BATCH_SCOPE:-none}"\nexit 7\n' >"$CG/test-scope.sh"
cg_run() {
    : >"$SCRATCH/cg.calls"
    rm -f "$SCRATCH/cg.ledger"
    OUT=$(cd "$CG" && env -u HIMMEL_BATCH_SCOPE -u HIMMEL_SUITE_SLOT_HELD -u SUITE_LOCK_WAIT \
        HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SEMAPHORE_DIR="$SCRATCH/cg-sem" HIMMEL_SUITE_LEDGER="$SCRATCH/cg.ledger" \
        STUB_CALLS="$SCRATCH/cg.calls" "$@" 2>&1); RC=$?
    CG_LOG="${OUT##*log: }"
    CG_LOG=$(cat "${CG_LOG%)}" 2>/dev/null || true)
}
cg_run env STUB_ARMED=1 bash quiet-run.sh suite -- bash test-scope.sh
assert_rc "armed suite: the suite's exit code survives the wrap" 7 "$RC"
assert_eq "armed suite: runs through cgroup-run" "--kind suite -- bash test-scope.sh" "$(cat "$SCRATCH/cg.calls")"
assert_contains "armed suite: output is in the quiet-run log" "scope=1" "$CG_LOG"
assert_contains "armed suite: the log names the caller's command" "cmd=bash test-scope.sh" "$CG_LOG"
assert_contains "armed suite: the ledger names the suite" 'test-scope.sh' "$(cat "$SCRATCH/cg.ledger" 2>/dev/null)"
cg_run env STUB_ARMED=0 bash quiet-run.sh suite -- bash test-scope.sh
assert_rc "unarmed suite: exit code" 7 "$RC"
assert_eq "unarmed suite: no wrap" "" "$(cat "$SCRATCH/cg.calls")"
cg_run env STUB_ARMED=1 HIMMEL_BATCH_SCOPE=1 bash quiet-run.sh suite -- bash test-scope.sh
assert_rc "suite already in a batch scope: exit code" 7 "$RC"
assert_eq "suite already in a batch scope: no second wrap" "" "$(cat "$SCRATCH/cg.calls")"
cg_run env STUB_ARMED=1 bash quiet-run.sh other -- bash test-scope.sh
assert_eq "another label: no wrap" "" "$(cat "$SCRATCH/cg.calls")"

CAPDIR="$SCRATCH/cap"
mkdir -p "$CAPDIR"
cat > "$CAPDIR/noisy.sh" <<'NOISY'
#!/usr/bin/env bash
i=0
while [ "$i" -lt 1000 ]; do
    printf 'noise line %05d padding padding padding padding padding padding padding padding padding\n' "$i"
    i=$((i + 1))
    [ "$i" -eq 500 ] && echo "FAIL: widget frobnicate broke at step 500"
done
echo "AssertionError: expected 1 got 2" >&2
exit 7
NOISY
cap_run() { OUT=$(cd "$REPO_ROOT" && env -u QUIET_RUN_UNCUT -u QUIET_RUN_MAX_BYTES HIMMEL_TMP_ROOT="$CAPDIR" TMPDIR="$CAPDIR" "$@" 2>&1); RC=$?; BYTES=$(printf '%s' "$OUT" | wc -c | tr -d ' '); }
assert_le() {
    local label="$1" max="$2" actual="$3"
    if [ "$actual" -le "$max" ]; then
        echo "PASS $label ($actual <= $max bytes)"
    else
        echo "FAIL $label - $actual bytes > $max"
        FAILED=$((FAILED + 1))
    fi
}

cap_run bash "$QUIET_RUN" noisy -- bash "$CAPDIR/noisy.sh"
assert_rc "cap default: exit code preserved" 7 "$RC"
assert_le "cap default: output within the byte cap" 16384 "$BYTES"
assert_contains "cap default: failing line kept" "FAIL: widget frobnicate broke at step 500" "$OUT"
assert_contains "cap default: stderr diagnostic kept" "AssertionError: expected 1 got 2" "$OUT"
assert_contains "cap default: log path named" "log: " "$OUT"

cap_run bash "$QUIET_RUN" --max-bytes 2048 noisy -- bash "$CAPDIR/noisy.sh"
assert_rc "cap 2048: exit code preserved" 7 "$RC"
assert_le "cap 2048: output within the byte cap" 2048 "$BYTES"
assert_contains "cap 2048: failing line kept" "FAIL: widget frobnicate broke at step 500" "$OUT"

cap_run env QUIET_RUN_MAX_BYTES=3000 bash "$QUIET_RUN" noisy -- bash "$CAPDIR/noisy.sh"
assert_le "cap env: output within the byte cap" 3000 "$BYTES"
assert_contains "cap env: failing line kept" "FAIL: widget frobnicate broke at step 500" "$OUT"

cap_run bash "$QUIET_RUN" --uncut noisy -- bash "$CAPDIR/noisy.sh"
assert_rc "uncut: exit code preserved" 7 "$RC"
assert_contains "uncut: first noise line present" "noise line 00000" "$OUT"
assert_contains "uncut: last noise line present" "noise line 00999" "$OUT"
if [ "$BYTES" -gt 60000 ]; then echo "PASS uncut: full output ($BYTES bytes)"; else echo "FAIL uncut: only $BYTES bytes"; FAILED=$((FAILED + 1)); fi

cap_run bash "$QUIET_RUN" okrun -- true
assert_rc "cap: success exit 0" 0 "$RC"
case "$OUT" in "OK quiet-run okrun "*) echo "PASS cap: success stays one OK line" ;; *) echo "FAIL cap: success line: $OUT"; FAILED=$((FAILED + 1)) ;; esac

for BADCAP in abc 0 -5 12x ""; do
    cap_run bash "$QUIET_RUN" --max-bytes "$BADCAP" noisy -- true
    assert_rc "invalid --max-bytes '$BADCAP' fails closed" 2 "$RC"
done
cap_run env QUIET_RUN_MAX_BYTES=abc bash "$QUIET_RUN" noisy -- true
assert_rc "invalid QUIET_RUN_MAX_BYTES fails closed" 2 "$RC"

echo ""
if [ "$FAILED" -eq 0 ]; then
    echo "All quiet-run.sh guard cases passed."
    exit 0
else
    echo "$FAILED case(s) failed."
    exit 1
fi
