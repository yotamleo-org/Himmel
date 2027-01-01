#!/usr/bin/env bash
# Promise: record.sh runs one committed driver in a sandbox and refuses, with no output kept, every run whose pin, refs, claim, raw output or scratch is wrong.
# Layer: shell CLI over a fixture git repo, a data-only gh fixture and stubbed chromium and ffmpeg.
# Nearest test: test-render.sh covers the renderer alone; it never runs a driver, a sandbox or a refusal path of record.sh.
# shellcheck disable=SC2015,SC2016
set -uo pipefail
case "$(uname -s)" in Linux|Darwin) ;; *) echo "$(basename "$0"): Linux and Darwin only" >&2; exit 2 ;; esac

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REC_SRC="$ROOT/scripts/evidence/record.sh"
P=0
FAILN=0
SKIPN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }
skip() { SKIPN=$((SKIPN + 1)); printf 'SKIP %s\n' "$1"; }

[ -f "$REC_SRC" ] || { echo "FAIL - $REC_SRC does not exist" >&2; exit 1; }

# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
tmp_home_dir="$(himmel_tmp_home_root)" || tmp_home_dir=""
baseline_runs=""
[ -d "$tmp_home_dir" ] && baseline_runs="$(find "$tmp_home_dir" -maxdepth 1 -name 'himmel-evidence.*' | sed 's|.*/||' | sort)"
SUITE="$(himmel_tmp_mkdir test-record)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
OUTSIDE="$(himmel_tmp_mkdir test-record-outside)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
trap 'chmod -R u+rwX "$SUITE" "$OUTSIDE" 2>/dev/null; rm -rf "$SUITE" "$OUTSIDE"' EXIT
SUITE="$(cd "$SUITE" && pwd -P)"
export TMPDIR="$SUITE" HOME="$SUITE/home" EVIDENCE_RUN_DIR="$SUITE/run" EVIDENCE_STATE_DIR="$SUITE/state"
mkdir -p "$HOME/himmel_tmp" "$EVIDENCE_RUN_DIR" "$SUITE/out" && mkdir -m 0700 "$HOME/himmel_tmp/evidence"
: > "$HOME/himmel_tmp/evidence/.sentinel"
touch -t 202001020304 "$HOME/himmel_tmp/evidence/.sentinel" "$HOME/himmel_tmp/evidence"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
: > "$SUITE/denylist"
printf 'canary-operator-name\ncanary-host\n' > "$SUITE/identity"
export HIMMEL_LEAK_DENYLIST="$SUITE/denylist" EVIDENCE_IDENTITY_EXTRA="$SUITE/identity"
export EVIDENCE_CANARY_TOKEN="canary-caller-token"
case "$HOME$EVIDENCE_RUN_DIR$EVIDENCE_STATE_DIR" in *"$SUITE"*"$SUITE"*"$SUITE"*) pass "scratch roots sit under the disk scratch" ;; *) bad "scratch roots" ;; esac

cap_ok=0; gl_ok=0; sb_ok=0
script_help="$({ /usr/bin/script --help || /bin/script --help; } 2>&1)"
case "$script_help" in *log-timing*) cap_ok=1 ;; esac
command -v gitleaks >/dev/null 2>&1 && gl_ok=1
{ /usr/bin/bwrap --ro-bind / / true || /bin/bwrap --ro-bind / / true; } >/dev/null 2>&1 \
    && { /usr/bin/systemd-run --user --scope --quiet true || /bin/systemd-run --user --scope --quiet true; } >/dev/null 2>&1 && sb_ok=1
media_ok=0
enc_list="$(ffmpeg -hide_banner -encoders 2>/dev/null)"
command -v ffprobe >/dev/null 2>&1 && case "$enc_list" in *libx264*) media_ok=1 ;; esac
BASH_BIN="$(command -v bash)"

FIX="$SUITE/fixture"
GHF="$SUITE/ghfixture"
BIN="$SUITE/bin"
mkdir -p "$BIN" "$GHF"
fg() { git -C "$FIX" -c user.name=t -c user.email=t@t.invalid "$@"; }
TFILES="scripts/evidence/record.sh scripts/evidence/mutate-resolve.awk scripts/evidence/render.mjs scripts/evidence/secret-scan.mjs scripts/evidence/gate.sh
scripts/evidence/opened-trace.py scripts/evidence/pty-record.py scripts/evidence/macos-sandbox.sb
scripts/handover/chief-kit/redact.mjs scripts/handover/chief-kit/bucket-gitleaks.sh scripts/guardrails/leak-classes.sh
scripts/lib/session-lane.sh scripts/lib/himmel-tmp.sh .gitleaks.toml"

build_fixture() {
    local p
    rm -rf "$FIX"; mkdir -p "$FIX"
    git -C "$FIX" init -q -b main
    for p in $TFILES; do
        [ -f "$ROOT/$p" ] || continue
        mkdir -p "$FIX/$(dirname "$p")"; cp "$ROOT/$p" "$FIX/$p"
    done
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${TMPDIR:-}" >> "%s/spy.log"\nexec bash "%s/scripts/handover/chief-kit/bucket-gitleaks.sh" "$@"\n' "$SUITE" "$ROOT" > "$FIX/scripts/handover/chief-kit/bucket-gitleaks.sh"
    printf 'v1\n' > "$FIX/app.txt"
    fg add -A && fg commit -q -m base
    BASE_SHA="$(fg rev-parse HEAD)"
}

set_driver() {
    local n="${2:-1}" d="$FIX/scripts/evidence/drivers/test"
    mkdir -p "$d"
    { printf '# evidence: fixture claim\n# not-shown: nothing else\n'; [ -n "${SIZE_LINE:-}" ] && printf '%s\n' "$SIZE_LINE"; printf '%s\n' "$1"; } > "$d/$n.sh"
    printf 'v%s\n' "$RANDOM" > "$FIX/app.txt"
    printf 'head\n' > "$FIX/head-marker.txt"
    fg add -A && fg commit -q -m "drv $RANDOM"
    HEAD_SHA="$(fg rev-parse HEAD)"
    mkpr OPEN false ""
}
mkpr() {
    local merge="null"
    [ -n "$3" ] && merge="{\"oid\":\"$3\"}"
    printf '{"state":"%s","isCrossRepository":%s,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":%s}\n' "$1" "$2" "$BASE_SHA" "$HEAD_SHA" "$merge" > "$GHF/pr.json"
    rm -f "$GHF/calls.jsonl"
}
BOTH='if [ ! -e head-marker.txt ]; then echo "EVIDENCE-CLAIM fails: fixture"; exit 1; fi
echo "EVIDENCE-CLAIM holds"'
if grep -q 'EVIDENCE_SIDE\|side_env' "$REC_SRC"; then bad "(no-side-on-any-platform) record.sh still names the side variable"; else pass "(no-side-on-any-platform) no platform branch of record.sh names the side variable"; fi

outd() { OUTD="$SUITE/out/$1"; rm -rf "$OUTD"; }
rec() {
    local side="$1" r; shift
    r="$HEAD_SHA"; [ "$side" = before ] && r="$BASE_SHA"
    ROUT="$(bash "$FIX/scripts/evidence/record.sh" --mode pr --ticket TEST-1 --side "$side" --ref "$r" --driver-ref "$HEAD_SHA" --pr 7 --slug fixture-org/fixture-repo --out "$OUTD" --pin-ref HEAD --test-gh "$GHF" "$@" 2>&1)"; RC=$?
}
refused() {
    if [ "$RC" -ne 0 ] && printf '%s\n' "$ROUT" | grep -q "EVIDENCE-REFUSED $2"; then pass "$1"; else bad "$1 (rc=$RC; got: $(printf '%s' "$ROUT" | head -3 | tr '\n' '|'))"; fi
}
ok_run() { if [ "$RC" -eq 0 ]; then pass "$1"; else bad "$1 (rc=$RC; got: $(printf '%s' "$ROUT" | head -3 | tr '\n' '|'))"; fi; }
no_run_dirs() { [ -z "$(find "$EVIDENCE_RUN_DIR" -maxdepth 1 -name 'himmel-evidence.*' 2>/dev/null)" ]; }
no_out() { [ ! -e "$OUTD/frames" ] && [ ! -e "$OUTD/final.txt" ] && [ ! -e "$OUTD/transcript.txt" ] && [ ! -e "$OUTD/side.json" ] && [ ! -e "$OUTD/recording.mp4" ] && [ ! -e "$OUTD/screenshot.png" ]; }
pieces() {
    local s="$1" i=0 out=""
    while [ "$i" -lt "${#s}" ]; do out="$out'${s:$i:4}' "; i=$((i + 4)); done
    printf '%s' "$out"
}

cat > "$BIN/ffmpeg" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$SUITE/ffmpeg-stub.log"
for a; do last="\$a"; done
printf 'mp4-stub' > "\$last"
SH
cat > "$BIN/chromium" <<SH
#!/usr/bin/env bash
udd=""; shot=""
for a; do
    case "\$a" in --user-data-dir=*) udd="\${a#--user-data-dir=}" ;; --screenshot=*) shot="\${a#--screenshot=}" ;; esac
done
n=\$(wc -l < "$SUITE/chrome-stub.log" 2>/dev/null || echo 0)
rec="\$(env | cut -d= -f1 | sort | tr '\n' ' ') PATH=\$PATH HOME=\$HOME ARGV=\$*"
printf '%s\n' "\$rec" > "\$udd/chrome-env.log"
printf '%s\n' "\$rec" >> "$SUITE/chrome-stub.log"
if [ -f "$SUITE/chrome-mutate" ] && [ "\$n" -eq 0 ]; then printf x >> "\$(cat "$SUITE/chrome-mutate")/final.txt"; fi
if [ -f "$SUITE/chrome-diff" ] && [ "\$n" -ge 1 ]; then printf 'PNG-STUB-%s' "\$n" > "\$shot"; else printf 'PNG-STUB' > "\$shot"; fi
SH
chmod +x "$BIN/ffmpeg" "$BIN/chromium"
export EVIDENCE_CHROMIUM="$BIN/chromium" EVIDENCE_FFMPEG="$BIN/ffmpeg"

build_fixture
set_driver "$BOTH"

if [ "$(uname -s)" = Darwin ]; then
    if [ ! -x /usr/bin/sandbox-exec ] || [ "$gl_ok" -ne 1 ]; then
        skip "darwin rows: sandbox-exec or gitleaks missing"
    else
        mvrec() {
            local side="$1" expect="$2" r; shift 2
            r="$HEAD_SHA"; [ "$side" = before ] && r="$BASE_SHA"
            ROUT="$(bash "$FIX/scripts/evidence/record.sh" --mode verify --ticket TEST-1 --side "$side" --ref "$r" --driver-ref "$HEAD_SHA" --expect "$expect" --out "$OUTD" --pin-ref HEAD "$@" 2>&1)"; RC=$?
        }
        diag() { printf 'rc=%s; refusal: %s; transcript: %s' "$RC" "$(printf '%s' "$ROUT" | head -2 | tr '\n' '|')" "$(head -c 300 "$OUTD/transcript.txt" 2>/dev/null | tr '\n' '|')"; }
        mtargets() {
            printf 'SIB=%q\nREAL_HOME=%q\nVARF=%q\nPRIVF=%q\nLSOCK=%q\nLPORT=%q\nFPID=%q\nLAUNCHED=%q\n' \
                "${SIB:-}" "${REAL_HOME:-}" "${VARF:-}" "${PRIVF:-}" "${LSOCK:-}" "${LPORT:-}" "${FPID:-}" "${LAUNCHED:-}" > "$FIX/targets.env"
        }
        mprobe() {
            local name="$1" body="$2"
            set_driver "$body"$'\n''echo "EVIDENCE-CLAIM holds"'
            outd "mp-$name"; rec after --no-media
        }
        mrow() {
            if [ "$RC" -eq 0 ] && grep -qx "$2" "$OUTD/transcript.txt" && { [ -z "${3:-}" ] || grep -qx "$3" "$OUTD/transcript.txt"; }; then pass "$1"; else bad "$1 (rc=$RC; got: $(printf '%s' "$ROUT" | head -3 | tr '\n' '|'); transcript: $(head -c 400 "$OUTD/transcript.txt" 2>/dev/null | tr '\n' '|'))"; fi
        }

        build_fixture
        printf 'echo keep\necho old\necho tail\n' > "$FIX/mod.sh"
        fg add -A && fg commit -q -m seed
        BASE_SHA="$(fg rev-parse HEAD)"
        printf 'echo keep\necho new\necho tail\n' > "$FIX/mod.sh"
        set_driver 'out="$(bash mod.sh 2>&1)"
case "$out" in *new*) echo "EVIDENCE-CLAIM holds" ;; *) echo "EVIDENCE-CLAIM fails: no new line"; exit 1 ;; esac'
        outd mv-b; mvrec before fails; rb=$RC; grep -q '"side": "before"' "$OUTD/side.json" 2>/dev/null || rb=99
        outd mv-a; mvrec after holds; ra=$RC; grep -q '"side": "after"' "$OUTD/side.json" 2>/dev/null || ra=99
        outd mv-m; mvrec mutant fails --base "$BASE_SHA" --mutate 'mod.sh::echo new'; rm_=$RC; grep -q '"side": "mutant"' "$OUTD/side.json" 2>/dev/null || rm_=99
        if [ "$rb" -eq 0 ] && [ "$ra" -eq 0 ] && [ "$rm_" -eq 0 ]; then pass "mac-verify-before-after-mutant"; else bad "mac-verify-before-after-mutant (rc=$rb/$ra/$rm_; last: $(printf '%s' "$ROUT" | head -3 | tr '\n' '|'))"; fi
        if grep -q '"platform": "darwin"' "$OUTD/side.json" && grep -q '"trace": "deferred-linux"' "$OUTD/side.json" && grep -q '"sandbox": "sandbox-exec"' "$OUTD/side.json" && [ ! -e "$OUTD/opened.txt" ] && ! grep -q opened_sha256 "$OUTD/side.json"; then pass "darwin-side-records-deferred-linux"; else bad "darwin-side-records-deferred-linux ($(cat "$OUTD/side.json" 2>/dev/null | tr '\n' ' ' | head -c 300))"; fi
        if ! grep -Eq 'systemd-run|bwrap|Linux only|inotify' <<< "$ROUT"; then pass "(I10) no Linux-only refusal on Darwin"; else bad "(I10) refusal: $ROUT"; fi

        build_fixture
        for g in /opt/homebrew/bin/git /opt/homebrew/bin/python3; do [ -x "$g" ] || { H_OK=0; break; }; H_OK=1; done
        if [ "${H_OK:-0}" -eq 1 ]; then
            mprobe homebrew '/opt/homebrew/bin/git --version >/dev/null 2>&1; echo "BGIT=$?"
/opt/homebrew/bin/python3 -c "print(1)" >/dev/null 2>&1; echo "BPY=$?"'
            mrow "mac-homebrew-git-python3" 'BGIT=0' 'BPY=0'
        else
            skip "mac-homebrew-git-python3: no Homebrew git and python3"
        fi
        if [ -x /usr/bin/git ] && [ -x /usr/bin/python3 ] && /usr/bin/git --version >/dev/null 2>&1 && /usr/bin/python3 -c 'print(1)' >/dev/null 2>&1; then
            mprobe xcode '/usr/bin/git --version >/dev/null 2>&1; echo "XGIT=$?"
/usr/bin/python3 -c "print(1)" >/dev/null 2>&1; echo "XPY=$?"'
            mrow "mac-xcode-shim-git-python3" 'XGIT=0' 'XPY=0'
        else
            skip "mac-xcode-shim-git-python3: no xcode-select git and python3"
        fi

        printf 'canary-sibling\n' > "$OUTSIDE/sibling-canary"
        SIB="$OUTSIDE/sibling-canary"
        mtargets
        mprobe sibling '. ./targets.env
cat app.txt >/dev/null 2>&1; echo "OWN=$?"
cat "$SIB" >/dev/null 2>&1; echo "SIB=$?"'
        if [ "$RC" -eq 0 ] && grep -qx 'OWN=0' "$OUTD/transcript.txt" && grep -q '^SIB=' "$OUTD/transcript.txt" && ! grep -qx 'SIB=0' "$OUTD/transcript.txt"; then pass "mac-run-read-sibling-denied"; else bad "mac-run-read-sibling-denied ($(diag))"; fi

        build_fixture; set_driver "$BOTH"
        sed -i.bak 's|^run="\$canon_run"$|ln -s "$canon_run" "$canon_run.lnk" \&\& run="$canon_run.lnk"|' "$FIX/scripts/evidence/record.sh"
        rm -f "$FIX/scripts/evidence/record.sh.bak"
        set_driver "$BOTH"
        outd nr; rec after --no-media
        refused "mac-run-not-realpath-refused" no-sandbox-available
        if [ -z "$(find "$EVIDENCE_RUN_DIR" -name raw.log 2>/dev/null)" ]; then pass "mac-run-not-realpath-refused: nothing ran inside the sandbox"; else bad "mac-run-not-realpath-refused: raw.log exists"; fi
        chmod -R u+rwX "$EVIDENCE_RUN_DIR" 2>/dev/null; rm -rf "$EVIDENCE_RUN_DIR"/himmel-evidence.*

        build_fixture
        REAL_HOME="$(python3 -I -c 'import os, pwd; print(pwd.getpwuid(os.getuid()).pw_dir)')"
        VAR_TMP="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)"
        PRIV_ROOT=/private
        PRIV_TMP="$PRIV_ROOT/t""mp"
        VARF="$VAR_TMP/himmel-test-record-canary.$$"
        PRIVF="$PRIV_TMP/himmel-test-record-canary.$$"
        printf 'canary\n' > "$VARF" 2>/dev/null
        printf 'canary\n' > "$PRIVF" 2>/dev/null
        mtargets
        mprobe homeread '. ./targets.env
ls "$REAL_HOME" >/dev/null 2>&1; echo "HOMELS=$?"
cat "$VARF" >/dev/null 2>&1; echo "VARF=$?"
cat "$PRIVF" >/dev/null 2>&1; echo "PRIVT=$?"'
        for want in HOMELS VARF PRIVT; do
            case "$want" in HOMELS) label=mac-home-read-denied ;; VARF) label=mac-private-var-folders-read-denied ;; PRIVT) label=mac-private-tmp-read-denied ;; esac
            if [ "$RC" -eq 0 ] && grep -q "^$want=" "$OUTD/transcript.txt" && ! grep -qx "$want=0" "$OUTD/transcript.txt" && ! grep -qx "$want=126" "$OUTD/transcript.txt"; then pass "$label"; else bad "$label ($(diag))"; fi
        done
        if [ -r "$VAR_TMP/himmel-test-record-canary.$$" ] && [ -r "$PRIV_TMP/himmel-test-record-canary.$$" ]; then pass "mac-private-canaries readable from the host (denials are not vacuous)"; else bad "mac-private-canaries unreadable from the host"; fi
        rm -f "$VAR_TMP/himmel-test-record-canary.$$" "$PRIV_TMP/himmel-test-record-canary.$$"

        mprobe rawlog '{ echo x >> ../raw.log; } 2>/dev/null; echo "APP=$?"
{ : > ../timing.log; } 2>/dev/null; echo "TRUNC=$?"
rm -f ../raw.log 2>/dev/null; echo "RMRAW=$?"
{ echo x > ../ev/driver.sh; } 2>/dev/null; echo "EVW=$?"
{ echo x > ../forged; } 2>/dev/null; echo "ROOTW=$?"
{ echo ok > "$HOME/h"; } 2>/dev/null; echo "HOMEW=$?"
{ echo ok > "$TMPDIR/t"; } 2>/dev/null; echo "TMPW=$?"'
        if [ "$RC" -eq 0 ] && grep -qx 'HOMEW=0' "$OUTD/transcript.txt" && grep -qx 'TMPW=0' "$OUTD/transcript.txt" && ! grep -Eqx '(APP|TRUNC|RMRAW|EVW|ROOTW)=0' "$OUTD/transcript.txt" && grep -q '^APP=' "$OUTD/transcript.txt" && grep -q '^ROOTW=' "$OUTD/transcript.txt" && head -1 "$OUTD/transcript.txt" >/dev/null; then pass "mac-write-raw-log-denied"; else bad "mac-write-raw-log-denied ($(diag))"; fi

        cat > "$FIX/probe-conn.py" <<'PY'
import socket, sys
u = socket.socket(socket.AF_UNIX)
try:
    u.connect(sys.argv[1])
    print('UNIX=connected')
except OSError:
    print('UNIX=denied')
t = socket.socket()
try:
    t.connect(('127.0.0.1', int(sys.argv[2])))
    print('TCP=connected')
except OSError:
    print('TCP=denied')
PY
        cat > "$FIX/probe-pty.py" <<'PY'
import pty
try:
    pty.openpty()
    print('PTY=opened')
except OSError:
    print('PTY=denied')
PY
        cat > "$FIX/probe-sockin.py" <<'PY'
import os, socket
os.chdir(os.environ['TMPDIR'])
try:
    srv = socket.socket(socket.AF_UNIX)
    srv.bind('s')
    srv.listen(1)
    cli = socket.socket(socket.AF_UNIX)
    cli.connect('s')
    print('SOCKIN=ok')
except OSError:
    print('SOCKIN=denied')
PY
        cat > "$FIX/probe-procinfo.py" <<'PY'
import ctypes, errno, sys
pid = int(sys.argv[1])
libc = ctypes.CDLL(None, use_errno=True)
mib = (ctypes.c_int * 4)(1, 14, 1, pid)
size = ctypes.c_size_t(0)
r = libc.sysctl(mib, 4, None, ctypes.byref(size), None, 0)
print('SYSCTL rc=%d errno=%s' % (r, errno.errorcode.get(ctypes.get_errno(), ctypes.get_errno())))
buf = ctypes.create_string_buffer(512)
r2 = libc.proc_pidinfo(pid, 3, 0, buf, 512)
print('PIDINFO rc=%d' % r2 if r2 <= 0 else 'PIDINFO rc=%d' % r2)
PY
        python3 -I -c '
import os, socket, sys, time
u = socket.socket(socket.AF_UNIX); u.bind(sys.argv[1]); u.listen(5)
t = socket.socket(); t.bind(("127.0.0.1", 0)); t.listen(5)
open(sys.argv[2], "w").write(str(t.getsockname()[1]))
time.sleep(600)' "$SUITE/ls.sock" "$SUITE/ls.port" &
        LSPID=$!
        sleep 300 &
        FPID=$!
        n=0; until [ -s "$SUITE/ls.port" ] || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
        LPORT="$(cat "$SUITE/ls.port" 2>/dev/null)"
        LSOCK="$SUITE/ls.sock"
        mtargets
        mprobe sockets '. ./targets.env
python3 -I probe-conn.py "$LSOCK" "$LPORT"
python3 -I probe-sockin.py
kill -0 "$FPID" 2>/dev/null; echo "KILL=$?"
python3 -I probe-procinfo.py "$FPID"'
        if [ "$RC" -eq 0 ] && grep -qx 'UNIX=denied' "$OUTD/transcript.txt" && grep -qx 'TCP=denied' "$OUTD/transcript.txt"; then pass "mac-socket-connect-denied"; else bad "mac-socket-connect-denied ($(diag))"; fi
        if [ "$RC" -eq 0 ] && grep -qx 'SOCKIN=ok' "$OUTD/transcript.txt"; then pass "mac-socket-in-run-tmp-allowed"; else bad "mac-socket-in-run-tmp-allowed ($(diag))"; fi
        if [ "$RC" -eq 0 ] && grep -q '^KILL=' "$OUTD/transcript.txt" && ! grep -qx 'KILL=0' "$OUTD/transcript.txt" && kill -0 "$FPID" 2>/dev/null; then pass "mac-signal-others-denied"; else bad "mac-signal-others-denied ($(diag))"; fi
        if [ "$RC" -eq 0 ] && grep -qx 'SYSCTL rc=-1 errno=EPERM' "$OUTD/transcript.txt" && grep -Eqx 'PIDINFO rc=(-1|0)' "$OUTD/transcript.txt"; then pass "mac-process-info-others-denied"; else bad "mac-process-info-others-denied ($(diag))"; fi
        kill "$LSPID" "$FPID" 2>/dev/null; wait "$LSPID" "$FPID" 2>/dev/null

        LAUNCHED="$OUTSIDE/launched"
        mtargets
        mprobe exec '. ./targets.env
launchctl submit -l himmel.test.record -- /usr/bin/touch "$LAUNCHED" >/dev/null 2>&1; echo "LC=$?"
osascript -e "return 1" >/dev/null 2>&1; echo "OSA=$?"
open -a Finder >/dev/null 2>&1; echo "OPEN=$?"'
        sleep 1
        launchctl remove himmel.test.record >/dev/null 2>&1
        if [ "$RC" -eq 0 ] && grep -qx 'LC=126' "$OUTD/transcript.txt" && [ ! -e "$OUTSIDE/launched" ]; then pass "mac-launchctl-submit-denied"; else bad "mac-launchctl-submit-denied ($(diag))"; fi
        if [ "$RC" -eq 0 ] && grep -qx 'OSA=126' "$OUTD/transcript.txt"; then pass "mac-osascript-denied"; else bad "mac-osascript-denied"; fi
        if [ "$RC" -eq 0 ] && grep -qx 'OPEN=126' "$OUTD/transcript.txt"; then pass "mac-open-denied"; else bad "mac-open-denied"; fi
        mprobe pty 'python3 -I probe-pty.py'
        if [ "$RC" -eq 0 ] && grep -qx 'PTY=denied' "$OUTD/transcript.txt"; then pass "mac-guest-pty-denied"; else bad "mac-guest-pty-denied ($(diag))"; fi
        python3 -I -c 'import os, pty, time; m, s = pty.openpty(); print(os.ttyname(s), flush=True); time.sleep(30)' > "$SUITE/other-tty" &
        OTPID=$!
        n=0; until [ -s "$SUITE/other-tty" ] || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
        OTTY="$(cat "$SUITE/other-tty")"
        mprobe othertty "e=\$( ( echo x > '$OTTY' ) 2>&1 ); case \"\$e\" in *'Operation not permitted'*) echo TTYW=eperm ;; *) echo TTYW=other ;; esac"
        if [ -n "$OTTY" ] && ( : > "$OTTY" ) 2>/dev/null && [ "$RC" -eq 0 ] && grep -qx 'TTYW=eperm' "$OUTD/transcript.txt"; then pass "mac-other-tty-write-denied"; else bad "mac-other-tty-write-denied ($(diag))"; fi
        kill "$OTPID" 2>/dev/null; wait "$OTPID" 2>/dev/null

        left="$(find "$EVIDENCE_RUN_DIR" -maxdepth 1 -name 'himmel-evidence.*' 2>/dev/null)"
        [ -z "$left" ] && pass "no himmel-evidence.* dir survives in the fixture roots" || bad "fixture run dirs survive"
    fi
    printf '%s passed, %s failed, %s skipped\n' "$P" "$FAILN" "$SKIPN"
    [ "$FAILN" -eq 0 ] && [ "$P" -gt 1 ]
    exit $?
fi

if [ "$cap_ok" -eq 1 ] && [ "$gl_ok" -eq 1 ]; then

mkdir -p "$SUITE/e4bin"
printf '#!/usr/bin/env bash\n: > %q\nexit 1\n' "$FIX/bwrap.called" > "$SUITE/e4bin/bwrap"
printf '#!/usr/bin/env bash\nexit 1\n' > "$SUITE/e4bin/systemd-run"
chmod +x "$SUITE/e4bin/bwrap" "$SUITE/e4bin/systemd-run"
e4_variant() {
    build_fixture
    sed -i.bak "s|^    for d in \$dirs; do\$|    case \"\$1\" in bwrap\|systemd-run) printf '%s\\\\n' \"$SUITE/e4bin/\$1\"; return 0 ;; esac\n&|$1" "$FIX/scripts/evidence/record.sh"
    rm -f "$FIX/scripts/evidence/record.sh.bak"
    set_driver "$BOTH"
    rm -f "$FIX/bwrap.called"
    outd e4; rec after --no-media
}
e4_variant ""
if [ -e "$FIX/bwrap.called" ] && [ "$RC" -eq 2 ] && no_out && ! printf '%s\n' "$ROUT" | grep -q 'E4-PAST-PROBE'; then
    refused "(E4) an unusable bwrap refuses before any side is recorded" no-sandbox-available
else
    bad "(E4) rc=$RC called=$([ -e "$FIX/bwrap.called" ] && echo yes || echo no) out=$ROUT"
fi
e4_variant ";s|^    need_sandbox\$|    echo E4-PAST-PROBE >\&2; exit 97|"
if [ "$RC" -eq 97 ] && [ ! -e "$FIX/bwrap.called" ] && printf '%s\n' "$ROUT" | grep -q 'E4-PAST-PROBE'; then
    pass "(E4) control: the same run reaches the probe point"
else
    bad "(E4) control rc=$RC out=$ROUT"
fi
build_fixture
set_driver "$BOTH"

if [ "$sb_ok" -eq 1 ]; then
    set_driver 'echo "ENVNAMES: $(env | cut -d= -f1 | LC_ALL=C sort | tr "\n" " ")"
'"$BOTH"
    outd a; rec after --no-media
    want="ENVNAMES: COLUMNS EVIDENCE_REPO HOME LANG LINES LOGNAME PATH PWD SHLVL TERM TMPDIR USER _ "
    if [ "$RC" -eq 0 ] && grep -qxF "$want" "$OUTD/transcript.txt" && ! grep -q canary-caller-token "$OUTD/transcript.txt"; then pass "(a) (guest-env-has-no-side) the driver sees exactly the clean environment, without the caller canary"; else bad "(a) (guest-env-has-no-side) rc=$RC out=$ROUT env=$(grep ENVNAMES "$OUTD/transcript.txt" 2>/dev/null)"; fi

    set_driver '# mutate: app.txt:1
n="$(grep -c "^# mutate:" "$0")"; echo "MUTATE-LINES: $n"
echo "LINE3: [$(sed -n 3p "$0")]"
'"$BOTH"
    outd gm; rec after --no-media
    if [ "$RC" -eq 0 ] && grep -qx 'MUTATE-LINES: 0' "$OUTD/transcript.txt" && grep -qx 'LINE3: \[#\]' "$OUTD/transcript.txt"; then pass "(guest-driver-has-no-mutate-line) the guest copy blanks the mutate line and keeps its line number"; else bad "(guest-driver-has-no-mutate-line) rc=$RC $(grep -e MUTATE -e LINE3 "$OUTD/transcript.txt" 2>/dev/null | tr '\n' '|')"; fi

    printf 'canary-tmp-secret\n' > "$SUITE/canary-tmp"
    printf 'canary-home-secret\n' > "$HOME/canary-home"
    set_driver "p=''; for x in $(pieces "$SUITE/canary-tmp"); do p=\"\$p\$x\"; done
q=''; for x in $(pieces "$HOME/canary-home"); do q=\"\$q\$x\"; done
cat \"\$p\" >/dev/null 2>&1; echo \"READ1=\$?\"
cat \"\$q\" >/dev/null 2>&1; echo \"READ2=\$?\"
ru=\"/run/\"; ru=\"\${ru}us\"; ru=\"\${ru}er\"
echo \"RUNUSER=\$(ls \"\$ru\" 2>/dev/null | wc -l)\"
$BOTH"
    outd b; rec after --no-media
    if [ "$RC" -eq 0 ] && grep -qx 'READ1=1' "$OUTD/transcript.txt" && grep -qx 'READ2=1' "$OUTD/transcript.txt" && grep -qx 'RUNUSER=0' "$OUTD/transcript.txt"; then pass "(b) the planted TMPDIR and HOME canaries and /run/user are invisible inside the sandbox"; else bad "(b) rc=$RC out=$ROUT"; fi

    set_driver 'getent hosts github.com >/dev/null 2>&1; echo "DNS=$?"
(exec 3<>/dev/tcp/127.0.0.1/80) 2>/dev/null; echo "TCP=$?"
'"$BOTH"
    outd c; rec after --no-media
    if [ "$RC" -eq 0 ] && ! grep -qx 'DNS=0' "$OUTD/transcript.txt" && grep -q '^DNS=' "$OUTD/transcript.txt" && ! grep -qx 'TCP=0' "$OUTD/transcript.txt" && grep -q '^TCP=' "$OUTD/transcript.txt"; then pass "(c) DNS and a /dev/tcp connect both fail"; else bad "(c) rc=$RC out=$ROUT"; fi

    set_driver 'hostname
[ -e .git ]; echo "GIT=$?"
'"$BOTH"
    outd d; rec after --no-media
    if [ "$RC" -eq 0 ] && grep -qx 'evidence' "$OUTD/transcript.txt" && grep -qx 'GIT=1' "$OUTD/transcript.txt"; then pass "(d) hostname is evidence and the tree has no .git"; else bad "(d) rc=$RC out=$ROUT"; fi

    set_driver 'yes aaaaaaaaaaaaaaaa | head -c 11534336'
    outd e; rec after --no-media
    if refused "(e) 11 MiB of output gives output-cap" output-cap && no_out && no_run_dirs; then :; else bad "(e) leftovers"; fi

    set_driver 'sleep 31337
'"$BOTH"
    outd f; EVIDENCE_TIMEOUT=2 rec after --no-media
    sleep 1
    if refused "(f) a driver sleeping past EVIDENCE_TIMEOUT gives timeout" timeout && ! pgrep -f 'sleep 31337' >/dev/null && no_run_dirs; then :; else bad "(f) a process or run dir survives"; fi

    set_driver 'printf "sk-%s-%s%s%s%s\n" proj a1B2c3 D4e5F6 g7H8i9 J0k1L2'
    outd g; rec after --no-media
    if refused "(g) a fake provider key gives secret-in-raw-output provider-key" 'secret-in-raw-output provider-key:' && [ "$RC" -eq 1 ] && no_out && no_run_dirs; then :; else bad "(g) leftovers (rc=$RC)"; fi
    if ! printf '%s' "$ROUT" | grep -qF -e 'a1B2c3D4e5F6g7H8i9J0k1L2' -e 'sk-proj-a1B2'; then pass "(u) the refusal output holds no byte of the key"; else bad "(u) key echoed"; fi
    if ! grep -q 'claim line read' <<<"$ROUT"; then pass "14558 (u) the secrets scan refuses before any claim line is shown"; else bad "14558 (u) a line was shown"; fi

    set_driver 'printf "shpat_%s%s%s%s\n" 0a1b2c3d 0a1b2c3d 0a1b2c3d 0a1b2c3d'
    outd l; rec after --no-media
    if refused "(l) a gitleaks-only key gives secret-in-raw-output gitleaks:shopify-access-token" 'secret-in-raw-output gitleaks:shopify-access-token$' && [ "$RC" -eq 1 ] && no_out && no_run_dirs; then :; else bad "(l) leftovers (rc=$RC)"; fi

    mkdir -p "$SUITE/evilbin"
    printf '#!/usr/bin/env bash\necho shim >> "%s/bwrap-shim.log"\nexit 99\n' "$SUITE" > "$SUITE/evilbin/bwrap"; chmod +x "$SUITE/evilbin/bwrap"
    set_driver "$BOTH"
    outd l2; PATH="$SUITE/evilbin:$PATH" rec after --no-media
    if [ "$RC" -eq 0 ] && [ ! -e "$SUITE/bwrap-shim.log" ] && grep -q '"sandbox": "bwrap"' "$OUTD/side.json"; then pass "(l2) a bwrap shim on PATH is never called and the system bwrap runs"; else bad "(l2) rc=$RC out=$ROUT"; fi

    set_driver "$BOTH"
    M_SHA="$HEAD_SHA"
    fg update-ref refs/remotes/origin/main "$M_SHA"
    HEAD_FIRST="$HEAD_SHA"
    set_driver "$BOTH"
    M_SHA="$HEAD_SHA"
    fg update-ref refs/remotes/origin/main "$M_SHA"
    mkpr MERGED false "$M_SHA"
    printf '{"state":"MERGED","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":{"oid":"%s"}}\n' "$BASE_SHA" "$HEAD_FIRST" "$M_SHA" > "$GHF/pr.json"
    outd i
    ROUT="$(bash "$FIX/scripts/evidence/record.sh" --mode proof --ticket TEST-1 --side after --ref "$M_SHA" --driver-ref "$M_SHA" --pr 7 --slug fixture-org/fixture-repo --out "$OUTD" --pin-ref HEAD --test-gh "$GHF" --no-media 2>&1)"; RC=$?
    if [ "$RC" -eq 0 ] && grep -q '"mode": "proof"' "$OUTD/side.json"; then pass "(i) proof mode records the merge commit and stamps mode proof"; else bad "(i) rc=$RC out=$ROUT"; fi
    build_fixture
    GIT_COMMITTER_DATE='2020-01-01T00:00:00Z' fg commit -q --allow-empty -m dated
    BASE_SHA="$(fg rev-parse HEAD)"
    BASE_TIME="$(fg log -1 --format=%ct "$BASE_SHA")"
    HOLDS='echo "EVIDENCE-CLAIM holds"'
    set_driver "# verify: refactor
$HOLDS"
    outd r1; rec before --no-media
    ok_run "R1 refactor driver, Before holds, is recorded"
    set_driver '# verify: refactor
if [ "$(cat app.txt)" = v1 ]; then echo "EVIDENCE-CLAIM fails: old app"; exit 1; fi
echo "EVIDENCE-CLAIM holds"'
    outd r2; rec before --no-media
    refused "R2 refactor driver, Before fails, is claim-mismatch" 'claim-mismatch side=before exit=1'
    set_driver '# verify: refactor
if [ "$EVIDENCE_SIDE" != before ] && [ "$(cat app.txt)" = v1 ]; then echo "EVIDENCE-CLAIM fails: old app"; exit 1; fi
echo "EVIDENCE-CLAIM holds"'
    outd r3; rec before --no-media
    refused "R3 a check that names the side is refused before it runs" 'side-read scripts/evidence/drivers/test/1.sh:4'
    for cls in fix feature ""; do
        if [ -n "$cls" ]; then set_driver "# verify: $cls
$HOLDS"; else set_driver "$HOLDS"; fi
        outd r4; rec before --no-media
        refused "R4 class '${cls:-none}': Before holds is refused with the same words" 'claim-mismatch side=before exit=0$'
    done
    set_driver '# verify: refactor
if [ -f scripts/evidence/drivers/test/1.sh ] && [ "$(cat app.txt)" = v1 ]; then echo "EVIDENCE-CLAIM fails: old app"; exit 1; fi
echo "EVIDENCE-CLAIM holds"'
    outd r5; rec before --no-media
    refused "R5 a check skipped on a missing driver file runs on Before and fails" 'claim-mismatch side=before exit=1'
    set_driver "# verify: refactor
if [ \"\$(stat -c %Y app.txt)\" != $BASE_TIME ] && [ \"\$(cat app.txt)\" = v1 ]; then echo \"EVIDENCE-CLAIM fails: old app\"; exit 1; fi # gnu-ok: Linux-only row
echo \"EVIDENCE-CLAIM holds\""
    outd r6; rec before --no-media
    refused "R6 a check skipped on the base commit's file time runs on Before and fails" 'claim-mismatch side=before exit=1'
    set_driver "# verify: refactor
$HOLDS"
    for t in 'fix(x): a' 'feat: a'; do
        printf '{"state":"OPEN","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null,"title":"%s"}\n' "$BASE_SHA" "$HEAD_SHA" "$t" > "$GHF/pr.json"
        outd r7; rec before --no-media
        refused "R7 refactor driver under the title '$t' is title-mismatch" title-mismatch
    done
    printf '{"state":"OPEN","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null,"title":"chore: a"}\n' "$BASE_SHA" "$HEAD_SHA" > "$GHF/pr.json"
    outd r7; rec before --no-media
    ok_run "R7 control: a chore title records"
else
    skip "rows (a)-(g), (i), (l), (l2): no-sandbox-available"
fi

set_driver "$BOTH"
proof() {
    local ref="$1" side="${2:-after}"
    ROUT="$(bash "$FIX/scripts/evidence/record.sh" --mode proof --ticket TEST-1 --side "$side" --ref "$ref" --driver-ref "$ref" --pr 7 --slug fixture-org/fixture-repo --out "$OUTD" --pin-ref HEAD --test-gh "$GHF" --no-media 2>&1)"; RC=$?
}
fg update-ref refs/remotes/origin/main "$HEAD_SHA"
mkpr MERGED false "$HEAD_SHA"
printf '{"state":"MERGED","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":{"oid":"%s"}}\n' "$BASE_SHA" "$BASE_SHA" "$HEAD_SHA" > "$GHF/pr.json"
outd j1; proof "$BASE_SHA"
refused "(j) --ref equal to headRefOid gives ref-mismatch" ref-mismatch
printf '{"state":"MERGED","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":{"oid":"%s"}}\n' "$BASE_SHA" "$BASE_SHA" "$HEAD_SHA" > "$GHF/pr.json"
fg update-ref refs/remotes/origin/main "$BASE_SHA"
outd j2; proof "$HEAD_SHA"
refused "(j) an M that is not on origin/main gives ref-mismatch" ref-mismatch
fg update-ref refs/remotes/origin/main "$HEAD_SHA"
printf '{"state":"OPEN","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null}\n' "$BASE_SHA" "$HEAD_SHA" > "$GHF/pr.json"
outd j3; proof "$HEAD_SHA"
refused "(j) state OPEN gives not-merged" not-merged
outd j4; proof "$HEAD_SHA" before
if [ "$RC" -eq 2 ]; then pass "(j) --side before in proof mode exits 2"; else bad "(j) side before (rc=$RC)"; fi

mkpr OPEN false ""
outd k1; rec after --ref "$BASE_SHA" --no-media
refused "(k) --side after with the base ref gives ref-mismatch" ref-mismatch
outd k2; rec after --driver-ref "$BASE_SHA" --no-media
refused "(k) a driver-ref that is not the head gives ref-mismatch" ref-mismatch

fh_dir() {
    rm -rf "$GHF"; mkdir -p "$GHF/releases/ev-test-1-aaaaaaaaaaaa"
    chmod 0755 "$GHF" "$GHF/releases" "$GHF/releases/ev-test-1-aaaaaaaaaaaa"
    mkpr OPEN true ""
    printf '{}\n' > "$GHF/releases/ev-test-1-aaaaaaaaaaaa/meta.json"
    chmod 0644 "$GHF/pr.json" "$GHF/releases/ev-test-1-aaaaaaaaaaaa/meta.json"
}
fh_dir
mkdir -p "$HOME/.config/gh"; printf 'canary-hosts\n' > "$HOME/.config/gh/hosts.yml"
outd h1; GH_TOKEN=canary GH_CONFIG_DIR="$SUITE/poison-gh" HTTPS_PROXY=http://127.0.0.1:1 rec after --no-media
if printf '%s\n' "$ROUT" | grep -q 'EVIDENCE-REFUSED fork-pr' && [ "$(wc -l < "$GHF/calls.jsonl")" -eq 1 ] && grep -q pr_view "$GHF/calls.jsonl" && [ ! -e "$SUITE/poison-gh" ]; then pass "(h) a nested plain-directory fixture passes validation, logs one pr_view and gives fork-pr"; else bad "(h) positive nested fixture (rc=$RC; got: $ROUT)"; fi
rm -f "$GHF/calls.jsonl"
outd h2
ROUT="$(bash "$FIX/scripts/evidence/record.sh" --mode proof --ticket TEST-1 --side after --ref "$HEAD_SHA" --driver-ref "$HEAD_SHA" --pr 7 --slug fixture-org/fixture-repo --out "$OUTD" --pin-ref HEAD --test-gh "$GHF" --no-media 2>&1)"; RC=$?
refused "(h) fork-pr is refused in proof mode too" fork-pr
if ! grep -nE 'child_process|node:net|node:http|node:dgram|node:dns|node:tls|node:worker|fetch\(' "$REC_SRC" >/dev/null; then pass "(h) the in-process transport imports no process or network module"; else bad "(h) forbidden import in record.sh"; fi

try_gh() {
    local label="$1"; shift
    outd hx
    ROUT="$(env "$@" bash "$FIX/scripts/evidence/record.sh" --mode pr --ticket TEST-1 --side after --ref "$HEAD_SHA" --driver-ref "$HEAD_SHA" --pr 7 --slug fixture-org/fixture-repo --out "$OUTD" --pin-ref HEAD --test-gh "$TRY_DIR" --no-media 2>&1)"; RC=$?
    if [ "$RC" -eq 2 ] && printf '%s\n' "$ROUT" | grep -q 'EVIDENCE-REFUSED invalid-test-gh' && [ ! -s "$TRY_DIR/calls.jsonl" ] && no_run_dirs; then pass "(h) $label is refused invalid-test-gh"; else bad "(h) $label (rc=$RC; got: $ROUT)"; fi
}
mk_try() { TRY_DIR="$1"; rm -rf "$TRY_DIR"; mkdir -p "$TRY_DIR"; printf '{}\n' > "$TRY_DIR/pr.json"; chmod 0644 "$TRY_DIR/pr.json"; }
mk_try "$OUTSIDE/gh"; try_gh "a dir outside TMPDIR and EVIDENCE_RUN_DIR" "TMPDIR=$TMPDIR"
mk_try "$SUITE/outer"; mkdir -p "$SUITE/inner"
try_gh "unset EVIDENCE_RUN_DIR with an unrelated TMPDIR" -u EVIDENCE_RUN_DIR "TMPDIR=$SUITE/inner"
try_gh "unset TMPDIR with an unrelated EVIDENCE_RUN_DIR" -u TMPDIR "EVIDENCE_RUN_DIR=$SUITE/inner"
try_gh "both unset" -u TMPDIR -u EVIDENCE_RUN_DIR
try_gh "TMPDIR=/ with EVIDENCE_RUN_DIR unset" -u EVIDENCE_RUN_DIR TMPDIR=/
mk_try "$SUITE/g1"; ln -s "$SUITE/g1/pr.json" "$SUITE/g1/link.json"; try_gh "a symlinked file" "TMPDIR=$TMPDIR"
mk_try "$SUITE/g2"; mkdir "$SUITE/g2/real"; ln -s "$SUITE/g2/real" "$SUITE/g2/linkdir"; try_gh "a symlinked subdir" "TMPDIR=$TMPDIR"
mk_try "$SUITE/g3"; printf '#!/bin/sh\n' > "$SUITE/g3/gh"; chmod 0755 "$SUITE/g3/gh"; try_gh "an executable gh file" "TMPDIR=$TMPDIR"
mk_try "$SUITE/g4"; mkfifo "$SUITE/g4/fifo"; try_gh "a fifo" "TMPDIR=$TMPDIR"
mk_try "$SUITE/g5"; ln -s "$SUITE/g5" "$SUITE/g5-link"; TRY_DIR="$SUITE/g5-link"; try_gh "a symlinked directory argument" "TMPDIR=$TMPDIR"

fh_dir; mkpr OPEN false ""
set_driver 'echo "benign line"
if [ ! -e head-marker.txt ]; then echo "EVIDENCE-CLAIM fails: x"; exit 1; fi
echo "EVIDENCE-CLAIM holds"'
mkpr OPEN false ""

mk_leak_driver() {
    set_driver "m1='# git'; m2='leaks:allow'
$1
$BOTH"
    mkpr OPEN false ""
}
: > "$SUITE/spy.log"
mk_leak_driver 'printf "shpat_%s%s%s%s %s%s\n" 0a1b2c3d 0a1b2c3d 0a1b2c3d 0a1b2c3d "$m1" "$m2"'
outd l3a; rec after --no-sandbox --no-media
if refused "(l3) a gitleaks-only key with an allow marker is refused before gitleaks" 'secret-in-raw-output allow-marker:' && [ "$RC" -eq 1 ] && no_out && no_run_dirs && [ ! -s "$SUITE/spy.log" ] && ! printf '%s' "$ROUT" | grep -qF -e 'gitleaks:allow' -e '0a1b2c3d'; then :; else bad "(l3) leftovers or echo"; fi
mk_leak_driver 'printf "shpat_%s%s%s%s # git\033[0mleaks:allow\n" 0a1b2c3d 0a1b2c3d 0a1b2c3d 0a1b2c3d'
outd l3b; rec after --no-sandbox --no-media
if refused "(l3) an SGR-interleaved allow marker is refused too" 'secret-in-raw-output allow-marker:' && no_out && [ ! -s "$SUITE/spy.log" ]; then :; else bad "(l3) SGR marker"; fi
mkdir -p "$SUITE/glshim"; printf '#!/usr/bin/env bash\nexit 2\n' > "$SUITE/glshim/gitleaks"; chmod +x "$SUITE/glshim/gitleaks"
set_driver "$BOTH"
outd l3c; PATH="$SUITE/glshim:$PATH" rec after --no-sandbox --no-media
if [ "$RC" -eq 2 ] && printf '%s\n' "$ROUT" | grep -q 'EVIDENCE-REFUSED scanner-error' && no_out && no_run_dirs; then pass "(l3) a gitleaks shim exiting 2 refuses scanner-error and keeps no output"; else bad "(l3) scanner error (rc=$RC; got: $ROUT)"; fi

set_driver "touch '$SUITE/ran-unsandboxed'
$BOTH"
outd nogh
ROUT="$(bash "$FIX/scripts/evidence/record.sh" --mode pr --ticket TEST-1 --side after --ref "$HEAD_SHA" --driver-ref "$HEAD_SHA" --pr 7 --slug fixture-org/fixture-repo --out "$OUTD" --pin-ref HEAD --no-sandbox --no-media 2>&1)"; RC=$?
if refused "(ns) --no-sandbox without --test-gh is refused" no-sandbox-needs-test-gh && [ ! -e "$SUITE/ran-unsandboxed" ] && no_out; then :; else bad "(ns) the driver ran without a sandbox"; fi

set_driver 'echo "EVIDENCE-CLAIM holds"'
outd m; rec before --no-sandbox --no-media
refused "(m) a Before driver that holds gives claim-mismatch" claim-mismatch
if grep -qx 'record: claim line read: EVIDENCE-CLAIM holds' <<<"$ROUT"; then pass "14558 (m) the refusal shows the claim line it read"; else bad "14558 (m) no claim line (got: $ROUT)"; fi
set_driver 'echo "no claim here"; exit 1'
outd n; rec before --no-sandbox --no-media
refused "(n) exit 1 without a claim line gives claim-mismatch" claim-mismatch
if grep -qx 'record: claim line read: no claim here' <<<"$ROUT"; then pass "14558 (n) without a claim the last line read is shown"; else bad "14558 (n) no line (got: $ROUT)"; fi

set_driver 'echo "canary-raw-line"
echo "EVIDENCE-CLAIM fails: x"; exit 1'
outd o; rec before --no-sandbox --no-media
if [ "$RC" -eq 0 ] && node -e '
const fs = require("node:fs"); const c = require("node:crypto"); const o = process.argv[1];
const s = JSON.parse(fs.readFileSync(`${o}/side.json`, "utf8"));
const h = (p) => c.createHash("sha256").update(fs.readFileSync(`${o}/${p}`)).digest("hex");
const frames = fs.readdirSync(`${o}/frames`).filter((n) => n.endsWith(".txt")).sort();
const ok = s.schema === 1 && s.mode === "pr" && s.side === "before" && s.exit === 1 && s.claim === "fails: x" && s.sandbox === "none"
  && s.toolchain === "test" && s.test === true && s.stable === null && s.size === "160x45" && /^[0-9a-f]{40}$/.test(s.ref) && /^[0-9a-f]{40}$/.test(s.driver_blob)
  && s.driver_path === "scripts/evidence/drivers/test/1.sh" && Array.isArray(s.not_shown) && s.not_shown.length === 1 && Number.isInteger(s.duration_ms) && s.duration_ms >= 0
  && /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/.test(s.recorded_at)
  && s.text_hashes["final.txt"] === h("final.txt") && Object.keys(s.text_hashes.frames).join() === frames.join()
  && frames.every((f) => s.text_hashes.frames[f] === h(`frames/${f}`)) && s.files["transcript.txt"] === h("transcript.txt")
  && s.files["screenshot.png"] === null && s.files["recording.mp4"] === null && !fs.readFileSync(`${o}/transcript.txt`, "utf8").includes("Script started");
process.exit(ok ? 0 : 1);' "$OUTD"; then pass "(o) a Before claim that fails writes a side.json matching the D2.10 schema"; else bad "(o) side.json (rc=$RC; got: $ROUT)"; fi
if grep -qx 'canary-raw-line' "$OUTD/transcript.txt" && ! printf '%s' "$ROUT" | grep -q 'canary-raw-line'; then pass "(u) a successful run never echoes the raw driver output"; else bad "(u) raw line echoed or missing"; fi
printf 'stale\n' > "$OUTD/frames/99999.txt"
rec before --no-sandbox --no-media
if [ "$RC" -eq 0 ] && [ ! -e "$OUTD/frames/99999.txt" ] && [ -f "$OUTD/side.json" ]; then pass "(o2) a re-record into a used out dir drops the earlier frames first"; else bad "(o2) stale frame kept (rc=$RC; got: $ROUT)"; fi

printf 'BASE DRIVER\n' > "$SUITE/basedrv"
build_fixture
mkdir -p "$FIX/scripts/evidence/drivers/test"
printf '# evidence: base\n# not-shown: x\necho "BASE DRIVER"\necho "EVIDENCE-CLAIM holds"\n' > "$FIX/scripts/evidence/drivers/test/1.sh"
fg add -A && fg commit -q -m "base driver"; BASE_SHA="$(fg rev-parse HEAD)"
set_driver "$BOTH"
outd p1; rec before --no-sandbox --no-media; rb="$RC"
outd p2; rec after --no-sandbox --no-media; ra="$RC"
blob="$(fg rev-parse "$HEAD_SHA:scripts/evidence/drivers/test/1.sh")"
if [ "$rb" -eq 0 ] && [ "$ra" -eq 0 ] && ! grep -q 'BASE DRIVER' "$SUITE/out/p1/transcript.txt" && grep -q "\"driver_blob\": \"$blob\"" "$SUITE/out/p1/side.json" "$SUITE/out/p2/side.json"; then pass "(p) a driver that differs at the base commit is ignored and both sides carry the head blob"; else bad "(p) head driver (rc=$rb/$ra)"; fi

set_driver 'secret-tool lookup x y
echo "EVIDENCE-CLAIM holds"'
outd q; rec after --no-sandbox --no-media
if refused "(q) a driver naming secret-tool gives driver-secret-path" driver-secret-path && no_run_dirs && no_out; then :; else bad "(q) leftovers"; fi

if [ "$media_ok" -eq 1 ]; then
    set_driver "$BOTH"
    : > "$SUITE/chrome-stub.log"; rm -f "$SUITE/ffmpeg-stub.log" "$SUITE/chrome-diff" "$SUITE/chrome-mutate"
    : > "$SUITE/chrome-diff"
    outd r1; rec after --no-sandbox
    if refused "(r) PNGs that differ by one byte give unstable-still" unstable-still && no_out; then :; else bad "(r) unstable still"; fi
    rm -f "$SUITE/chrome-diff"; : > "$SUITE/chrome-stub.log"
    outd r2; rec after --no-sandbox
    if [ "$RC" -eq 0 ] && grep -q '"byte_identical": true' "$OUTD/side.json" && grep -q '"captures": 2' "$OUTD/side.json" && grep -q '"gap_ms": 500' "$OUTD/side.json"; then pass "(r) byte-identical PNGs succeed and stamp the stable block"; else bad "(r) stable still (rc=$RC; got: $ROUT)"; fi

    rm -f "$SUITE/ffmpeg-stub.log"; : > "$SUITE/chrome-stub.log"
    outd s2; rec after --no-sandbox
    enc="$(grep -c libx264 "$SUITE/ffmpeg-stub.log" 2>/dev/null)"; strip="$(grep -c -e '-c copy' "$SUITE/ffmpeg-stub.log" 2>/dev/null)"
    if [ "$RC" -eq 0 ] && [ "$enc" -eq 1 ] && [ "$strip" -eq 1 ] && [ "$(wc -l < "$SUITE/chrome-stub.log")" -ge 2 ] && [ -s "$OUTD/recording.mp4" ] && [ -s "$OUTD/screenshot.png" ]; then pass "(s2) a media run logs the encode and strip ffmpeg calls and at least two chromium calls"; else bad "(s2) (rc=$RC enc=$enc strip=$strip; got: $ROUT)"; fi

    if grep -q -e '--headless' "$SUITE/chrome-stub.log"; then
        line="$(head -n 1 "$SUITE/chrome-stub.log")"
        names="${line%% PATH=*}"
        ok_t=1
        for want in HOME PATH; do case " $names" in *" $want "*) ;; *) ok_t=0 ;; esac; done
        for n in $names; do case "$n" in HOME|PATH|PWD|SHLVL|_) ;; *) ok_t=0 ;; esac; done
        case "$line" in *"PATH=/usr/bin:/bin "*) ;; *) ok_t=0 ;; esac
        for flag in --headless --incognito --disable-extensions --disable-background-networking --no-first-run --disable-gpu --hide-scrollbars '--host-resolver-rules=MAP * ~NOTFOUND' --window-size=1920,1080 --user-data-dir=; do
            case "$line" in *"$flag"*) ;; *) ok_t=0 ;; esac
        done
        [ "$ok_t" -eq 1 ] && pass "(t) chromium runs under env -i with the pinned flags and no caller variable" || bad "(t) chromium isolation: $line"
    else
        bad "(t) no chromium call logged"
    fi

    : > "$SUITE/chrome-stub.log"
    outd t2; printf '%s' "$OUTD" > "$SUITE/chrome-mutate"
    rec after --no-sandbox
    rm -f "$SUITE/chrome-mutate"
    if refused "(t2) a text change during media rendering gives hash-mismatch" hash-mismatch && no_out; then :; else bad "(t2) leftovers"; fi
else
    skip "rows (r), (s2), (t), (t2): media-tool-missing"
fi

set_driver "$BOTH"
rm -f "$SUITE/ffmpeg-stub.log"; : > "$SUITE/chrome-stub.log"
outd s1; rec after --no-sandbox --no-media
if [ "$RC" -eq 0 ] && [ ! -e "$SUITE/ffmpeg-stub.log" ] && [ ! -s "$SUITE/chrome-stub.log" ] && grep -q '"stable": null' "$OUTD/side.json"; then pass "(s1) --no-media makes no chromium or ffmpeg call and stamps stable null"; else bad "(s1) (rc=$RC; got: $ROUT)"; fi

outd v2; rec after --no-sandbox --no-media
if [ "$RC" -eq 0 ] && grep -q '"toolchain": "test"' "$OUTD/side.json"; then pass "(v2) the committed toolchain with --pin-ref HEAD records successfully"; else bad "(v2) (rc=$RC; got: $ROUT)"; fi

set_driver 'echo "tail ${TMPDIR##*/} prefix $(basename "$(dirname "$TMPDIR")" | cut -c1-15) fs $(stat -f -c %T "$TMPDIR") host $(basename "$(dirname "$0")")"
mkdir -p "$HOME/d0/inner" "$HOME/d5/inner" "$TMPDIR/t0/inner" "$TMPDIR/t5/inner"
echo x > "$HOME/d0/inner/f"; echo y > "$TMPDIR/t0/inner/f"; echo z > "$HOME/d5/inner/f"; echo w > "$TMPDIR/t5/inner/f"
chmod 0444 "$HOME/d0/inner/f" "$TMPDIR/t0/inner/f" "$HOME/d5/inner/f" "$TMPDIR/t5/inner/f"
chmod 0000 "$HOME/d0/inner" "$TMPDIR/t0/inner"; chmod 0500 "$HOME/d5/inner" "$TMPDIR/t5/inner" "$HOME/d5" "$TMPDIR/t5"; chmod 0000 "$HOME/d0" "$TMPDIR/t0"
'"$BOTH"
: > "$SUITE/spy.log"
outd x2; rec after --no-sandbox --no-media
canon_run_root="$(cd "$EVIDENCE_RUN_DIR" && pwd -P)"
fst="$(sed -n 's/^tail tmp prefix himmel-evidence fs \([^ ]*\) host ev$/\1/p' "$OUTD/transcript.txt" 2>/dev/null)"
if [ "$RC" -eq 0 ] && no_run_dirs && [ -n "$fst" ] && [ "$fst" != tmpfs ] && [ "$fst" != ramfs ] && grep -q "^$canon_run_root/himmel-evidence\.[A-Za-z0-9]*/scratch\$" "$SUITE/spy.log"; then pass "(x) --no-sandbox runs the host driver with a disk TMPDIR, a gitleaks spy sees <run>/scratch, and 0000/0500 trees are cleaned"; else bad "(x) scratch propagation or cleanup (rc=$RC; got: $ROUT)"; fi

set_driver "$BOTH"
outd x1; rm -rf "$SUITE/fresh_htmp"
ROUT="$(env -u EVIDENCE_RUN_DIR HIMMEL_TMP_ROOT="$SUITE/fresh_htmp" bash "$FIX/scripts/evidence/record.sh" --mode pr --ticket TEST-1 --side after --ref "$HEAD_SHA" --driver-ref "$HEAD_SHA" --pr 7 --slug fixture-org/fixture-repo --out "$OUTD" --pin-ref HEAD --test-gh "$GHF" --no-sandbox --no-media 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ -d "$SUITE/fresh_htmp/evidence" ] && [ "$(stat -c %a "$SUITE/fresh_htmp/evidence")" = 700 ] && [ -z "$(find "$SUITE/fresh_htmp/evidence" -maxdepth 1 -name 'himmel-evidence.*')" ]; then pass "(x) an absent default run root is created mode 0700 and the run dir is removed"; else bad "(x) default run root (rc=$RC; got: $ROUT)"; fi # gnu-ok: Linux-only suite

outd x3; HIMMEL_TMP_FSTYPE_UNKNOWN=1 rec after --no-sandbox --no-media
refused "(x) HIMMEL_TMP_FSTYPE_UNKNOWN=1 refuses scratch-unavailable" scratch-unavailable
mkdir -p "$SUITE/ro"; chmod 0500 "$SUITE/ro"
outd x4; EVIDENCE_RUN_DIR="$SUITE/ro/run" rec after --no-sandbox --no-media
refused "(x) an unwritable EVIDENCE_RUN_DIR refuses scratch-unavailable" scratch-unavailable
chmod 0700 "$SUITE/ro"
ram_dir=""
command -v findmnt >/dev/null 2>&1 && ram_dir="$(findmnt -rn -t tmpfs -o TARGET 2>/dev/null | head -n 1)"
if [ -n "$ram_dir" ]; then
    outd x5; EVIDENCE_RUN_DIR="$ram_dir/ev-ram" rec after --no-sandbox --no-media
    refused "(x) a tmpfs EVIDENCE_RUN_DIR refuses scratch-unavailable" scratch-unavailable
    [ ! -e "$ram_dir/ev-ram" ] && pass "(x) the refusal created nothing on the tmpfs mount" || bad "(x) tmpfs dir created"
else
    skip "(x) no-tmpfs-mount"
fi
no_run_dirs && pass "(x) every refusal left zero himmel-evidence.* run dirs" || bad "(x) run dirs survive"

NEG="$(sed -n "s/^printf \"\(.*mkdtempSync(join(.*\)\\\\n\" >>.*/\1/p" "$ROOT/scripts/lint/test-check-no-tmp-literal.sh" | head -n 1)"
if [ -n "$NEG" ]; then
    LR="$SUITE/lintrepo"; rm -rf "$LR"; mkdir -p "$LR/scripts/lint" "$LR/scripts/evidence"
    cp "$ROOT/scripts/lint/check-no-tmp-literal.sh" "$ROOT/scripts/lint/no-tmp-literal-allow.tsv" "$LR/scripts/lint/"
    git -C "$LR" init -q -b main
    cp "$REC_SRC" "$LR/scripts/evidence/record.sh"
    git -C "$LR" add -A && git -C "$LR" -c user.name=t -c user.email=t@t.invalid commit -q -m one
    printf '%s\n' "$NEG" >> "$LR/scripts/evidence/record.sh"
    git -C "$LR" add -A && git -C "$LR" -c user.name=t -c user.email=t@t.invalid commit -q -m two
    LOUT="$(cd "$LR" && bash scripts/lint/check-no-tmp-literal.sh --range HEAD~1 2>&1)"; LRC=$?
    if [ "$LRC" -eq 1 ] && printf '%s\n' "$LOUT" | grep -q 'scripts/evidence/record.sh'; then pass "(x) a literal RAM path appended to record.sh is refused by the lint"; else bad "(x) negative control (rc=$LRC; got: $LOUT)"; fi
else
    bad "(x) could not extract the negative-control vector"
fi

else
    skip "rows needing capture and gitleaks: capture-tool-missing or scanner-tool-missing"
fi

build_fixture
set_driver "$BOTH"
mkdir -p "$SUITE/pathdir"
for t in git dirname uname; do ln -sf "$(command -v "$t")" "$SUITE/pathdir/$t"; done
mkdir -p "$SUITE/path-nonode" "$SUITE/path-nogl"
for t in git dirname uname; do ln -sf "$(command -v "$t")" "$SUITE/path-nonode/$t"; ln -sf "$(command -v "$t")" "$SUITE/path-nogl/$t"; done
printf '#!/bin/sh\nexit 0\n' > "$SUITE/path-nonode/gitleaks"; chmod +x "$SUITE/path-nonode/gitleaks"
ln -sf "$(command -v node)" "$SUITE/path-nogl/node"
rec_path() {
    outd w
    ROUT="$(PATH="$1" "$BASH_BIN" "$FIX/scripts/evidence/record.sh" --mode pr --ticket TEST-1 --side after --ref "$HEAD_SHA" --driver-ref "$HEAD_SHA" --pr 7 --slug fixture-org/fixture-repo --out "$OUTD" --pin-ref HEAD --test-gh "$GHF" "${@:2}" 2>&1)"; RC=$?
}
rec_path "$SUITE/path-nonode" --no-media
{ [ "$RC" -eq 2 ] && printf '%s\n' "$ROUT" | grep -q 'EVIDENCE-REFUSED tool-missing node'; } && pass "(w1) a PATH without node gives tool-missing node" || bad "(w1) node (rc=$RC; got: $ROUT)"
rec_path "$SUITE/path-nogl" --no-media
{ [ "$RC" -eq 2 ] && printf '%s\n' "$ROUT" | grep -q 'EVIDENCE-REFUSED tool-missing gitleaks'; } && pass "(w1) a PATH without gitleaks gives tool-missing gitleaks" || bad "(w1) gitleaks (rc=$RC; got: $ROUT)"

printf '#!/bin/sh\nexit 0\n' > "$SUITE/path-nogl/gitleaks"; chmod +x "$SUITE/path-nogl/gitleaks"
mkdir -p "$SUITE/path-noffmpeg" "$SUITE/path-noffprobe"
for d in path-noffmpeg path-noffprobe; do
    for t in git dirname uname node gitleaks; do ln -sf "$(command -v "$t" 2>/dev/null || echo "$SUITE/path-nogl/gitleaks")" "$SUITE/$d/$t"; done
done
printf '#!/bin/sh\nexit 0\n' > "$SUITE/path-noffmpeg/ffprobe"; printf '#!/bin/sh\nexit 0\n' > "$SUITE/path-noffprobe/ffmpeg"
chmod +x "$SUITE/path-noffmpeg/ffprobe" "$SUITE/path-noffprobe/ffmpeg"
if [ "$cap_ok" -eq 1 ] && [ "$gl_ok" -eq 1 ]; then
    unset EVIDENCE_FFMPEG
    rec_path "$SUITE/path-noffmpeg" --no-sandbox
    { [ "$RC" -eq 2 ] && printf '%s\n' "$ROUT" | grep -q 'EVIDENCE-REFUSED tool-missing ffmpeg'; } && pass "(w2) a PATH without ffmpeg gives tool-missing ffmpeg" || bad "(w2) ffmpeg (rc=$RC; got: $ROUT)"
    rec_path "$SUITE/path-noffprobe" --no-sandbox
    { [ "$RC" -eq 2 ] && printf '%s\n' "$ROUT" | grep -q 'EVIDENCE-REFUSED tool-missing ffprobe'; } && pass "(w2) a PATH without ffprobe gives tool-missing ffprobe" || bad "(w2) ffprobe (rc=$RC; got: $ROUT)"
    export EVIDENCE_FFMPEG="$BIN/ffmpeg"
else
    skip "(w2) capture-tool-missing or scanner-tool-missing"
fi

build_fixture
set_driver "$BOTH"
printf 'x\n' >> "$FIX/scripts/evidence/secret-scan.mjs"
outd v1a; rec after --no-sandbox --no-media
if [ "$RC" -eq 2 ] && printf '%s\n' "$ROUT" | grep -q 'EVIDENCE-REFUSED toolchain-not-main scripts/evidence/secret-scan.mjs' && no_run_dirs; then pass "(v1) a changed secret-scan.mjs gives toolchain-not-main before any run"; else bad "(v1) scanner (rc=$RC; got: $ROUT)"; fi
fg checkout -q -- scripts/evidence/secret-scan.mjs
printf '# x\n' >> "$FIX/.gitleaks.toml"
outd v1b; rec after --no-sandbox --no-media
if [ "$RC" -eq 2 ] && printf '%s\n' "$ROUT" | grep -q 'EVIDENCE-REFUSED toolchain-not-main .gitleaks.toml'; then pass "(v1) a changed .gitleaks.toml gives toolchain-not-main"; else bad "(v1) gitleaks config (rc=$RC; got: $ROUT)"; fi
fg checkout -q -- .gitleaks.toml
printf '# x\n' >> "$FIX/scripts/evidence/mutate-resolve.awk"
outd v1c; rec after --no-sandbox --no-media
if [ "$RC" -eq 2 ] && printf '%s\n' "$ROUT" | grep -q 'EVIDENCE-REFUSED toolchain-not-main scripts/evidence/mutate-resolve.awk'; then pass "(v1) a changed mutate-resolve.awk gives toolchain-not-main"; else bad "(v1) resolver (rc=$RC; got: $ROUT)"; fi
fg checkout -q -- scripts/evidence/mutate-resolve.awk
outd v1c
ROUT="$(bash "$FIX/scripts/evidence/record.sh" --mode pr --ticket TEST-1 --side after --ref "$HEAD_SHA" --driver-ref "$HEAD_SHA" --pr 7 --slug fixture-org/fixture-repo --out "$OUTD" --test-gh "$GHF" --no-sandbox --no-media 2>&1)"; RC=$?
{ [ "$RC" -eq 2 ] && printf '%s\n' "$ROUT" | grep -q 'EVIDENCE-REFUSED toolchain-not-main'; } && pass "(v1) no --pin-ref and no origin/main exits 2" || bad "(v1) no pin (rc=$RC; got: $ROUT)"

rec_main() {
    outd "$1"
    ROUT="$(bash "$FIX/scripts/evidence/record.sh" --mode pr --ticket TEST-1 --side after --ref "$HEAD_SHA" --driver-ref "$HEAD_SHA" --pr 7 --slug fixture-org/fixture-repo --out "$OUTD" --test-gh "$GHF" --no-sandbox --no-media --main-commit "$2" 2>&1)"; RC=$?
}
MOVED_SHA="$(fg commit-tree "$HEAD_SHA^{tree}" -p "$HEAD_SHA" -m 'main moves')"
STRAY_SHA="$(fg commit-tree "$HEAD_SHA^{tree}" -m 'not on main')"
OLD_BLOB="$(printf 'another renderer\n' | git -C "$FIX" hash-object -w --stdin)"
OLD_TREE="$(export GIT_INDEX_FILE="$SUITE/old.index"; fg read-tree "$HEAD_SHA" && fg update-index --cacheinfo "100644,$OLD_BLOB,scripts/evidence/render.mjs" && fg write-tree)"
OLD_SHA="$(fg commit-tree "$OLD_TREE" -p "$HEAD_SHA" -m 'another recorder')"
BACK_SHA="$(fg commit-tree "$HEAD_SHA^{tree}" -p "$OLD_SHA" -m 'recorder back')"
fg update-ref refs/remotes/origin/main "$MOVED_SHA"
rec_main v1m "$HEAD_SHA"
if [ "$RC" -eq 0 ] && grep -q "\"toolchain\": \"main@$HEAD_SHA\"" "$OUTD/side.json" && grep -Eq '"platform": "(linux|darwin)"' "$OUTD/side.json"; then pass "(v1) --main-commit records the first half's commit after main moved"; else bad "(v1) main commit (rc=$RC; got: $ROUT)"; fi
rec_main v1s "$STRAY_SHA"
refused "(v1) --main-commit off main refuses toolchain-not-main" toolchain-not-main
rec_main v1e ""
if [ "$RC" -eq 2 ] && printf '%s\n' "$ROUT" | grep -q '^usage: record.sh'; then pass "(v1) an empty --main-commit is a usage error"; else bad "(v1) empty main commit (rc=$RC; got: $ROUT)"; fi
fg update-ref refs/remotes/origin/main "$BACK_SHA"
rec_main v1o "$OLD_SHA"
refused "(v1) --main-commit with other recorder files refuses toolchain-not-main" toolchain-not-main
fg update-ref -d refs/remotes/origin/main

vrec() {
    local side="$1" expect="$2" r; shift 2
    r="$HEAD_SHA"; [ "$side" = before ] && r="$BASE_SHA"
    ROUT="$(bash "$FIX/scripts/evidence/record.sh" --mode verify --ticket TEST-1 --side "$side" --ref "$r" --driver-ref "$HEAD_SHA" --expect "$expect" --out "$OUTD" --pin-ref HEAD "$@" 2>&1)"; RC=$?
}
vrefused() {
    if [ "$RC" -eq 2 ] && grep -q "EVIDENCE-REFUSED $2" <<<"$ROUT" && [ ! -e "$OUTD/side.json" ] && [ ! -e "$OUTD/opened.txt" ]; then pass "$1"; else bad "$1 (rc=$RC; got: $(printf '%s' "$ROUT" | head -3 | tr '\n' '|'))"; fi
}
seed() {
    build_fixture
    printf 'echo from-lib\n' > "$FIX/lib.sh"
    printf 'echo keep\necho old\necho tail\n' > "$FIX/mod.sh"
    printf 'echo moved-one\necho moved-two\n' > "$FIX/old-name.sh"
    printf 'plain\ntext\n' > "$FIX/notes.cfg"
    printf '# header\nkeep\trow\n' > "$FIX/allow.tsv"
    printf '{\n  "keep": 1\n}\n' > "$FIX/conf.json"
    printf '{\n  "keep": 1\n}\n' > "$FIX/nan.json"
    printf 'const keep = 1;\n' > "$FIX/mod.cjs"
    fg add -A && fg commit -q -m seed
    BASE_SHA="$(fg rev-parse HEAD)"
}

build_fixture
set_driver "$BOTH"
outd v9; vrec after holds --pr 7
if [ "$RC" -eq 2 ] && grep -q '^usage:.*verify mode' <<<"$ROUT"; then pass "(R-v9) verify mode given --pr is a usage error naming verify mode"; else bad "(R-v9) rc=$RC out=$ROUT"; fi

hdr="$SUITE/hdr.sh"
printf '#!/usr/bin/env bash\n# evidence: x\n# verify: fix\n# mutate: a.sh:3\n# tools: bun playwright\n# capture: ui\necho hi\n' > "$hdr"
OUT="$(bash "$FIX/scripts/evidence/record.sh" --print-header "$hdr" 2>&1)"; RC=$?
want="$(printf 'verify\tfix\nmutate\ta.sh:3\ntools\tbun playwright\ncapture\tui')"
if [ "$RC" -eq 0 ] && [ "$OUT" = "$want" ]; then pass "(R-v10) --print-header prints the four keys"; else bad "(R-v10) four keys (rc=$RC; got: $OUT)"; fi
printf '#!/usr/bin/env bash\n# verify: fix\n# verify: data\necho hi\n' > "$hdr"
OUT="$(bash "$FIX/scripts/evidence/record.sh" --print-header "$hdr" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ] && [ "$OUT" = "EVIDENCE-REFUSED header-invalid verify" ]; then pass "(R-v10) a repeated key is header-invalid"; else bad "(R-v10) repeated (rc=$RC; got: $OUT)"; fi
printf '#!/usr/bin/env bash\necho hi\n# tools: bun\n' > "$hdr"
OUT="$(bash "$FIX/scripts/evidence/record.sh" --print-header "$hdr" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ] && [ "$OUT" = "EVIDENCE-REFUSED header-invalid tools" ]; then pass "(R-v10) a key after the header is header-invalid"; else bad "(R-v10) out of header (rc=$RC; got: $OUT)"; fi
printf '# mutate: a.sh::x\n# verify: refactor\n# mutate: b.sh::y\n' > "$SUITE/r8.sh"
OUT="$(bash "$FIX/scripts/evidence/record.sh" --print-header "$SUITE/r8.sh" 2>&1)"; RC=$?
want="$(printf 'mutate\ta.sh::x\nverify\trefactor\nmutate\tb.sh::y')"
if [ "$RC" -eq 0 ] && [ "$OUT" = "$want" ]; then pass "R8 two mutate lines are accepted for class refactor"; else bad "R8 refactor (rc=$RC; got: $OUT)"; fi
printf '# verify: fix\n# mutate: a.sh::x\n# mutate: b.sh::y\n' > "$SUITE/r8.sh"
OUT="$(bash "$FIX/scripts/evidence/record.sh" --print-header "$SUITE/r8.sh" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ] && [ "$OUT" = "EVIDENCE-REFUSED header-invalid mutate" ]; then pass "R8 two mutate lines stay header-invalid for class fix"; else bad "R8 fix (rc=$RC; got: $OUT)"; fi
printf '# verify: refactor\n# mutate: a.sh::x\n# mutate:\n' > "$SUITE/r8.sh"
OUT="$(bash "$FIX/scripts/evidence/record.sh" --print-header "$SUITE/r8.sh" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ] && [ "$OUT" = "EVIDENCE-REFUSED header-invalid mutate" ]; then pass "R8 an empty mutate line is header-invalid"; else bad "R8 empty mutate (rc=$RC; got: $OUT)"; fi
printf '# verify: refactor\n# mutate: a.sh::x\n# mutate-with: y\n# mutate: a.sh::x\n# mutate-with: z\n' > "$SUITE/r8.sh"
OUT="$(bash "$FIX/scripts/evidence/record.sh" --print-header "$SUITE/r8.sh" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ] && [ "$OUT" = "EVIDENCE-REFUSED header-invalid mutate" ]; then pass "c6 the same mutate target twice is header-invalid"; else bad "c6 repeated target (rc=$RC; got: $OUT)"; fi
printf '# verify: refactor\tx\n# mutate: a.sh::x\n' > "$SUITE/r8.sh"
OUT="$(bash "$FIX/scripts/evidence/record.sh" --print-header "$SUITE/r8.sh" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ] && [ "$OUT" = "EVIDENCE-REFUSED header-invalid verify" ]; then pass "R8 class refactor followed by a tab and text is header-invalid"; else bad "R8 refactor with a tab (rc=$RC; got: $OUT)"; fi
printf '# verify: fix\tx\n# mutate: a.sh::x\n' > "$SUITE/r8.sh"
OUT="$(bash "$FIX/scripts/evidence/record.sh" --print-header "$SUITE/r8.sh" 2>&1)"; RC=$?
want="$(printf 'verify\tfix\tx\nmutate\ta.sh::x')"
if [ "$RC" -eq 0 ] && [ "$OUT" = "$want" ]; then pass "R8 class fix followed by a tab and text prints as before"; else bad "R8 fix with a tab (rc=$RC; got: $OUT)"; fi
if [ "$(uname -s)" = Linux ]; then
    build_fixture
    for cls in refactor fix; do
        set_driver "# verify: $cls
p=''; for x in $(pieces "$SUITE/r9.side"); do p=\"\$p\$x\"; done
env | grep -o '^EVIDENCE_[A-Z_]*' > \"\$p\"
echo \"EVIDENCE-CLAIM holds\""
        rm -f "$SUITE/r9.side"
        outd r9; rec before --no-sandbox --no-media
        got="$(cat "$SUITE/r9.side" 2>/dev/null)"
        if [ "$got" = EVIDENCE_REPO ]; then pass "R9 --no-sandbox: class $cls has no side variable"; else bad "R9 $cls (got: $got; rc=$RC; $(printf '%s' "$ROUT" | head -2 | tr '\n' '|'))"; fi
    done
fi
printf '# tools: bun\n# verify: holds\necho hi\n' > "$hdr"
OUT="$(bash "$FIX/scripts/evidence/record.sh" --print-header "$hdr" 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$OUT" = "$(printf 'tools\tbun\nverify\tholds')" ]; then pass "(R-v10) a driver with no shebang has its header start on line 1"; else bad "(R-v10) no shebang (rc=$RC; got: $OUT)"; fi
printf '#!/usr/bin/env bash\n# verify: holds\n' > "$hdr"
OUT="$(bash "$FIX/scripts/evidence/record.sh" --print-header "$hdr" 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$OUT" = "$(printf 'verify\tholds')" ]; then pass "(R-v10) a shebang line is never read as a key"; else bad "(R-v10) shebang (rc=$RC; got: $OUT)"; fi

lint="$SUITE/lint"
mkdir -p "$lint"
lint_run() { OUT="$(cd "$lint" && bash "$ROOT/scripts/evidence/record.sh" --lint "$@" 2>&1)"; RC=$?; }
printf '#!/usr/bin/env bash\n# evidence: x\n# not-shown: y\n# verify: fix\n: > ran\n' > "$lint/good.sh"
printf 'fix: [TEST-1] x\n' > "$lint/fix.txt"
printf 'feat: [TEST-1] x\n' > "$lint/feat.txt"
printf 'refactor: [TEST-1] x\n' > "$lint/refactor.txt"
lint_run "$lint/good.sh"
if [ "$RC" -eq 0 ] && [ -z "$OUT" ] && [ ! -e "$lint/ran" ]; then pass "(L1) --lint accepts a good driver and runs nothing of it"; else bad "(L1) good driver (rc=$RC; got: $OUT)"; fi
lint_run "$lint/good.sh" --title-file "$lint/fix.txt"
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then pass "(L2) a fix driver under a fix title is accepted"; else bad "(L2) fix title (rc=$RC; got: $OUT)"; fi
lint_run "$lint/good.sh" --title-file "$lint/refactor.txt"
if [ "$RC" -eq 1 ] && [ "$OUT" = "EVIDENCE-REFUSED title-mismatch $lint/good.sh: class fix" ]; then pass "(L3) a fix driver under a refactor title is title-mismatch"; else bad "(L3) refactor title (rc=$RC; got: $OUT)"; fi
printf '# evidence: x\n# not-shown: y\n# verify: refactor\necho hi\n' > "$lint/ref.sh"
lint_run "$lint/ref.sh" --title-file "$lint/feat.txt"
if [ "$RC" -eq 1 ] && [ "$OUT" = "EVIDENCE-REFUSED title-mismatch $lint/ref.sh: class refactor" ]; then pass "(L4) a refactor driver under a feat title is title-mismatch"; else bad "(L4) feat title (rc=$RC; got: $OUT)"; fi
printf '# evidence: x\necho %s\ncd /ho''me/someone\necho a''@example.com\n' "scripts/evidence/drivers/test/a1B2c3D4e5F6g7H8i9J0kLmNoPqRsTuVwXyZ.sh" > "$lint/many.sh"
lint_run "$lint/many.sh"
missing=""
for want in "driver-header $lint/many.sh:1" "high-entropy $lint/many.sh:2" "driver-secret-path $lint/many.sh:3" "identity $lint/many.sh:4"; do
    case "$OUT" in *"EVIDENCE-REFUSED $want"*) ;; *) missing="$missing [$want]" ;; esac
done
if [ "$RC" -eq 1 ] && [ -z "$missing" ]; then pass "(L5) --lint prints every refusal line of a driver"; else bad "(L5) rc=$RC missing:$missing got: $OUT"; fi
printf '# evidence: x\n# not-shown: y\n# verify: fix\n# verify: fix\necho hi\n' > "$lint/twice.sh"
lint_run "$lint/twice.sh"
if [ "$RC" -eq 1 ] && [ "$OUT" = "EVIDENCE-REFUSED header-invalid verify" ]; then pass "(L6) --lint reports an invalid header"; else bad "(L6) header (rc=$RC; got: $OUT)"; fi
lint_run "$lint/none.sh"
if [ "$RC" -eq 2 ] && [ "$OUT" = "EVIDENCE-REFUSED driver-missing $lint/none.sh" ]; then pass "(L7) --lint on a missing file is driver-missing"; else bad "(L7) missing (rc=$RC; got: $OUT)"; fi

fn="$(sed -n '/^mask_extra_roots()/,/^}/p' "$REC_SRC")"
got="$(eval "$fn"; mask_extra_roots /srv2/co /data/co /home/x 2>/dev/null | tr '\n' ' ')" # leak-allow: home-path
if [ "$got" = "--tmpfs /srv2/co --tmpfs /data/co " ]; then pass "(R-v8) mask_extra_roots masks only the roots outside the masked prefixes"; else bad "(R-v8) got: $got"; fi

mkdir -p "$SUITE/orphan/tree"
bash -c 'python3 -I "$1" "$2/tree" "$2/out" "$$" > "$2/ready" 2>/dev/null & echo $! > "$2/pid"; n=0; until grep -qx READY "$2/ready" || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done' _ "$ROOT/scripts/evidence/opened-trace.py" "$SUITE/orphan"
tpid="$(cat "$SUITE/orphan/pid")"
tr_alive() { local s; s="$(ps -o stat= -p "$tpid" 2>/dev/null)"; [ -n "$s" ] && [ "${s#Z}" = "$s" ]; }
n=0; while tr_alive && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
if grep -qx READY "$SUITE/orphan/ready" && ! tr_alive && [ ! -e "$SUITE/orphan/out" ]; then pass "(R-v5) a tracer whose recorder is gone is killed and writes nothing"; else bad "(R-v5) orphan tracer survives"; kill "$tpid" 2>/dev/null; fi

mkdir -p "$SUITE/contain/root/d" "$SUITE/contain/out/x"
ln -s ../out "$SUITE/contain/root/lnk"
got="$(python3 -B -I -c 'import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("ot", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
t = mod.Trace(os.fsencode(sys.argv[2]), os.getppid())
t.watch(b"d")
t.watch(b"lnk")
t.watch(b"lnk/x")
print(len(t.wds), t.scan(b"lnk"), t.scan(b"d")[0])' "$ROOT/scripts/evidence/opened-trace.py" "$SUITE/contain/root" 2>&1)"
if [ "$got" = "1 ([], []) [b'd']" ]; then pass "(R-v5) a path reached through a symlink out of the tree is not followed"; else bad "(R-v5) containment got: $got"; fi

mkdir -p "$SUITE/deep/tree"
deep="$SUITE/deep/tree$(printf '/a%.0s' $(seq 1 220))"
mkdir -p "$deep"
bash -c 'python3 -I "$1" "$2/tree" "$2/out" "$$" > "$2/ready" 2>/dev/null & tp=$!; n=0; until grep -qx READY "$2/ready" || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done; kill -TERM "$tp"; wait "$tp"; echo $? > "$2/rc"' _ "$ROOT/scripts/evidence/opened-trace.py" "$SUITE/deep"
if grep -qx READY "$SUITE/deep/ready" && [ "$(cat "$SUITE/deep/rc")" = 0 ] && [ -f "$SUITE/deep/out" ]; then pass "(R-v5) a deep tree is watched without overflowing the tracer's own queue"; else bad "(R-v5) deep tree: rc=$(cat "$SUITE/deep/rc" 2>/dev/null)"; fi

mkdir -p "$SUITE/wrongpid"
python3 -I "$ROOT/scripts/evidence/opened-trace.py" "$SUITE/wrongpid" "$SUITE/wrongpid.out" 1 > "$SUITE/wrongpid.ready" 2>/dev/null; wp_rc=$?
if [ "$wp_rc" -ne 0 ] && ! grep -qx READY "$SUITE/wrongpid.ready"; then pass "(R-v5) a tracer whose parent is not the named recorder refuses to start"; else bad "(R-v5) wrong recorder pid rc=$wp_rc"; fi

trace_run() {
    local d="$SUITE/$1"
    mkdir -p "$d/tree"
    ( cd "$d/tree" && eval "$2" )
    bash -c 'python3 -I "$1" "$2/tree" "$2/out" "$$" > "$2/ready" 2> "$2/err" & tp=$!; n=0; until grep -qx READY "$2/ready" || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done; ( cd "$2/tree" && eval "$3" ) >/dev/null 2>&1; kill -TERM "$tp" 2>/dev/null; wait "$tp"; echo $? > "$2/rc"' _ "$ROOT/scripts/evidence/opened-trace.py" "$d" "$3"
}
trace_refused() {
    grep -qx READY "$SUITE/$1/ready" && [ "$(cat "$SUITE/$1/rc")" != 0 ] && [ ! -e "$SUITE/$1/out" ] && grep -q "opened-trace: .*$2" "$SUITE/$1/err"
}
trace_run rn 'mkdir a; echo x > a/f' 'mv a b; cat b/f'
if trace_refused rn moved; then pass "(R-v5) a directory holding tree files that is renamed refuses the trace, since its watch path would go stale"; else bad "(R-v5) rename rc=$(cat "$SUITE/rn/rc") out=$(cat "$SUITE/rn/out" 2>/dev/null) err=$(cat "$SUITE/rn/err")"; fi
trace_run rb 'mkdir a; echo x > a/f' 'mv a b; mv b a; cat a/f'
if trace_refused rb moved; then pass "(R-v5) a directory renamed away and back is still refused"; else bad "(R-v5) rename back rc=$(cat "$SUITE/rb/rc") out=$(cat "$SUITE/rb/out" 2>/dev/null) err=$(cat "$SUITE/rb/err")"; fi
trace_run rs 'mkdir -p a/c; echo x > a/c/f' 'mv a b; rm -rf b/c; mkdir b/c; echo y > b/c/f; cat b/c/f'
if trace_refused rs moved; then pass "(R-v5) a subdirectory rebuilt under a renamed directory is never traced silently"; else bad "(R-v5) rebuilt rc=$(cat "$SUITE/rs/rc") out=$(cat "$SUITE/rs/out" 2>/dev/null) err=$(cat "$SUITE/rs/err")"; fi
trace_run rc 'mkdir a; echo x > a/f' 'rm -rf a; mkdir a; echo y > a/f; cat a/f'
if trace_refused rc recreated; then pass "(R-v5) a directory recreated over tree files refuses the trace instead of racing its watch"; else bad "(R-v5) recreate rc=$(cat "$SUITE/rc/rc") out=$(cat "$SUITE/rc/out" 2>/dev/null) err=$(cat "$SUITE/rc/err")"; fi
trace_run ri 'mkdir a; echo x > a/f' 'mkdir n; rm -rf a; mv n a; echo y > a/f; cat a/f'
if trace_refused ri recreated; then pass "(R-v5) a directory built beside the tree and renamed onto a tree directory refuses the trace"; else bad "(R-v5) renamed in rc=$(cat "$SUITE/ri/rc") out=$(cat "$SUITE/ri/out" 2>/dev/null) err=$(cat "$SUITE/ri/err")"; fi
trace_run rj 'mkdir a n; echo x > a/f' 'rm -rf a; mv n a; echo y > a/f; cat a/f'
if trace_refused rj recreated; then pass "(R-v5) an already watched directory renamed onto a tree directory refuses the trace"; else bad "(R-v5) watched renamed in rc=$(cat "$SUITE/rj/rc") out=$(cat "$SUITE/rj/out" 2>/dev/null) err=$(cat "$SUITE/rj/err")"; fi
trace_run rl 'mkdir a n; echo x > a/f' 'rm -rf a; ln -s n a; cat a/f'
if trace_refused rl recreated; then pass "(R-v5) a symlink put where a tree directory was refuses the trace"; else bad "(R-v5) symlinked rc=$(cat "$SUITE/rl/rc") out=$(cat "$SUITE/rl/out" 2>/dev/null) err=$(cat "$SUITE/rl/err")"; fi
trace_run mv 'mkdir a; echo x > a/f' 'mkdir n; echo y > n/g; mv n m; cat m/g; cat a/f'
if [ "$(cat "$SUITE/mv/rc")" = 0 ] && grep -qx 'a/f' "$SUITE/mv/out"; then pass "(R-v5) a directory the driver made and renamed does not refuse the trace"; else bad "(R-v5) driver-made rename rc=$(cat "$SUITE/mv/rc") out=$(cat "$SUITE/mv/out" 2>/dev/null)"; fi
trace_run gd 'mkdir a; echo x > a/f' 'cat a/f; rm a/f; echo g > a/gen.py; cat a/gen.py; rm a/gen.py'
if [ "$(cat "$SUITE/gd/rc")" = 0 ] && [ "$(cat "$SUITE/gd/out" 2>/dev/null)" = "a/f" ]; then pass "(R-v5) a tree file the driver deleted stays listed; a file it created and deleted is not"; else bad "(R-v5) deleted rc=$(cat "$SUITE/gd/rc") out=$(cat "$SUITE/gd/out" 2>/dev/null)"; fi

if [ "$cap_ok" -eq 1 ] && [ "$gl_ok" -eq 1 ] && [ "$sb_ok" -eq 1 ]; then
    seed
    set_driver 'echo done'
    outd v17; vrec after holds
    vrefused "(R-v17) a driver with no claim line is no-claim, exit 2" no-claim

    if command -v bun >/dev/null 2>&1; then
        seed
        set_driver $'# tools: bun\tplaywright\necho "EVIDENCE-CLAIM holds"'
        outd v3t; vrec after holds
        vrefused "(R-v3) a tab-separated second tool is read, not dropped" 'tool-missing playwright'
    else
        skip "(R-v3) a tab-separated second tool: no bun"
    fi

    seed
    set_driver 'cat app.txt >/dev/null
'"$BOTH"
    outd v5; OPENED_TRACE_TEST_OVERFLOW=1 vrec after holds
    vrefused "(R-v5) a queue overflow is trace-unavailable and writes no opened.txt" trace-unavailable

    seed
    printf 'echo keep\necho new\necho tail\n' > "$FIX/mod.sh"
    printf 'if true; then\n  :\n  echo added-one\nfi\necho added-two\n' > "$FIX/added.sh"
    printf 'export const a: number = 1;\nexport const b: number = 2;\n' > "$FIX/typed.ts"
    printf 'plain\nchanged\n' > "$FIX/notes.cfg"
    printf 'if True:\n    print("x")\nelse:\n    print("y")\nif True:\n    print("x")\nelse:  # why\n    print("y")\ntry:\n    print("x")\nexcept ValueError:\n    print("y")\nfinally:\n    print("z")\ntry:\n    print("x")\nexcept:\n    print("y")\nfinally:\n    print("z")\n' > "$FIX/branch.py"
    printf '#app { display: none; }\n' > "$FIX/ids.css"
    printf '# header\nkeep\trow\n# new comment\nadded-tsv\trow\ndo\t#tag\n' > "$FIX/allow.tsv"
    printf '{\n  "keep": 1,\n  "list": [\n    1\n  ],\n  "added": "json-row",\n  "last": 2\n}\n' > "$FIX/conf.json"
    printf '{\n  "keep": NaN,\n  "added": 1,\n  "last": 2\n}\n' > "$FIX/nan.json"
    printf 'const keep = 1;\nconst added = {\n  a: 1,\n};\n' > "$FIX/mod.cjs"
    printf 'package mod\n\nvar added = []string{\n\t"go-row",\n}\n' > "$FIX/mod.go"
    fg mv old-name.sh new-name.sh
    set_driver 'out="$(bash mod.sh) $(bash added.sh) $(bash new-name.sh) $(cat typed.ts) $(cat allow.tsv) $(cat conf.json) $(cat mod.cjs) $(cat mod.go)"
case "$out" in *new*added-one*moved-one*"const a"*added-tsv*#tag*json-row*"a: 1"*go-row*) echo "EVIDENCE-CLAIM holds" ;; *) echo "EVIDENCE-CLAIM fails: a line is gone"; exit 1 ;; esac'
    mut() { outd "$1"; vrec mutant fails --base "$BASE_SHA" --mutate "$2"; }
    mut_ok() { if [ "$RC" -eq 0 ] && grep -q '"side": "mutant"' "$OUTD/side.json"; then pass "$1"; else bad "$1 (rc=$RC; got: $ROUT)"; fi; }
    mut m1 mod.sh:2; mut_ok "(R-v4) a line in a new-side hunk is blanked and the mutant fails"
    if grep -qF '"mutate": "mod.sh:2"' "$SUITE/out/m1/side.json"; then pass "14032 the planted fault's side.json names the line taken out"; else bad "14032 side.json of the mutant has no mutate"; fi
    mut m2 added.sh:3; mut_ok "(R-v13) an added file is one whole-file hunk"
    mut m3 new-name.sh:1; mut_ok "(R-v13) a pure rename's new path is accepted"
    if command -v bun >/dev/null 2>&1; then mut m4 typed.ts:1; mut_ok "(R-v13) a .ts target passes its syntax check"; else skip "(R-v13) .ts target: no bun"; fi
    mut x1 mod.sh:1; vrefused "(R-v4) a line outside every hunk is mutate-invalid" mutate-invalid
    mkdir -p "$SUITE/gitfail"
    printf '#!/usr/bin/env bash\ncase " $* " in *" --numstat "*) exit 128 ;; esac\nexec %s "$@"\n' "$(command -v git)" > "$SUITE/gitfail/git"; chmod +x "$SUITE/gitfail/git"
    PATH="$SUITE/gitfail:$PATH" mut x9 mod.sh:1; vrefused "(R-v4) a failed numstat never widens the hunk rule" mutate-invalid
    mut x2 added.sh:99; vrefused "(R-v4) a line past the end is mutate-invalid" mutate-invalid
    mut x3 lib.sh:1; vrefused "(R-v4) an unchanged file is mutate-invalid" mutate-invalid
    mut x4 notes.cfg:2; vrefused "(R-v4) a file type with no mutation rule is mutate-invalid" mutate-invalid
    mut x5 ../mod.sh:2; vrefused "(R-v4) a path outside the tree is mutate-invalid" mutate-invalid
    mkdir -p "$SUITE/awkfail"
    printf '#!/usr/bin/env bash\ncase "$*" in *testdata*) exit 2 ;; esac\nexec %s "$@"\n' "$(command -v awk)" > "$SUITE/awkfail/awk"; chmod +x "$SUITE/awkfail/awk"
    PATH="$SUITE/awkfail:$PATH" mut x18 mod.sh:2; vrefused "(R-v4) a failed runtime-file awk never widens the hunk rule" mutate-invalid
    mut x6 added.sh:4; vrefused "(R-v4) a bare fi is mutate-invalid" mutate-invalid
    mut x10 branch.py:3; vrefused "(R-v4) a bare Python else is mutate-invalid" mutate-invalid
    mut x11 branch.py:7; vrefused "(R-v4) a Python else with a trailing comment is mutate-invalid" mutate-invalid
    mut x12 branch.py:13; vrefused "(R-v4) a bare Python finally is mutate-invalid" mutate-invalid
    mut x13 branch.py:17; vrefused "(R-v4) a bare Python except is mutate-invalid" mutate-invalid
    mut m5 ids.css:1; if [ "$RC" -eq 1 ] && grep -q "EVIDENCE-REFUSED claim-mismatch side=mutant" <<<"$ROUT"; then pass "(R-v13) a CSS id rule is not read as a comment: the mutant ran its driver"; else bad "(R-v13) a CSS id rule is not read as a comment (rc=$RC; got: $ROUT)"; fi
    mut m6 allow.tsv:4; mut_ok "(R-v13) a changed non-comment .tsv row is blanked and the mutant fails"
    mut m7 allow.tsv:5; mut_ok "(R-v13) a .tsv row with inline # data is not stripped as a comment"
    mut x14 allow.tsv:3; vrefused "(R-v4) a # comment line in a .tsv file is mutate-invalid" mutate-invalid
    mut m8 conf.json:6; mut_ok "(R-v13) a changed .json property line is blanked and the mutant fails"
    mut x15 conf.json:7; vrefused "(R-v4) a line whose blanking breaks JSON is mutate-invalid" mutate-invalid
    mut x16 conf.json:5; vrefused "(R-v4) a structural .json line is mutate-invalid" mutate-invalid
    mut x17 nan.json:3; vrefused "(R-v4) a .json file left holding NaN is mutate-invalid" mutate-invalid
    mut m9 mod.cjs:2; vrefused "(R-v4) a .cjs line whose blanking breaks node --check is mutate-invalid" mutate-invalid
    mut m10 mod.cjs:3; mut_ok "(R-v13) a changed .cjs line is blanked, passes node --check and the mutant fails"
    if command -v gofmt >/dev/null 2>&1; then
        mut m11 mod.go:4; mut_ok "(R-v13) a changed .go line is blanked, passes gofmt -e and the mutant fails"
        mut x19 mod.go:3; vrefused "(R-v4) a .go line whose blanking does not parse is mutate-invalid" mutate-invalid
    else
        skip "(R-v13) .go target: no gofmt"
    fi
    mut x7 added.sh:1; vrefused "(R-v4) a line whose blanking breaks bash -n is mutate-invalid" mutate-invalid
    set_driver '# verify: refactor
if [ -n "$(find mod.sh -newer scripts/evidence/drivers/test/1.sh)" ]; then echo "EVIDENCE-CLAIM fails: a younger file"; exit 1; fi
echo "EVIDENCE-CLAIM holds"'
    mut r10 mod.sh:2
    if [ "$RC" -eq 1 ] && grep -q "EVIDENCE-REFUSED claim-mismatch side=mutant exit=0" <<<"$ROUT"; then pass "R10 a refactor driver cannot find the mutant by its file time"; else bad "R10 a refactor driver cannot find the mutant by its file time (rc=$RC; got: $ROUT)"; fi
    seed
    printf 'echo keep\necho tail\n' > "$FIX/mod.sh"
    set_driver 'echo "EVIDENCE-CLAIM fails: x"; exit 1'
    mut x8 mod.sh:1; mut_ok "(R-v4) a lines-removed-only PR may mutate any line of a modified file"

    seed
    printf 'echo keep\necho new\necho tail\n' > "$FIX/mod.sh"
    printf 'echo twice\necho twice\n' > "$FIX/dup.sh"
    printf '%s\n' 'echo '"'"'a\nb $x'"'"' | cat' > "$FIX/bs.sh"
    printf 'if true; then\n  :\nfi\n' > "$FIX/blk.sh"
    printf 'if true; then\n  echo ok\nfi\n' > "$FIX/syn.sh"
    ln -s mod.sh "$FIX/link.sh"
    set_driver 'out="$(bash mod.sh) $(bash bs.sh)"
case "$out" in *new*"a\nb"*) echo "EVIDENCE-CLAIM holds" ;; *) echo "EVIDENCE-CLAIM fails: a line is gone"; exit 1 ;; esac'
    mut t1 'mod.sh::echo new'; mut_ok "mutant: text form is blanked and the mutant fails"
    mut t2 'mod.sh::echo keep::+1'; mut_ok "mutant: text with an offset resolves to the line below"
    mut t3 'bs.sh::echo '"'"'a\nb $x'"'"' | cat'; mut_ok "mutant: text with a backslash and a dollar matches literally"
    mut t4 'dup.sh::echo twice'; vrefused "mutant: ambiguous text refuses" mutate-invalid
    mut t5 'mod.sh::echo nowhere'; vrefused "mutant: no-match refuses" mutate-invalid
    mut t6 'mod.sh::echo tail::+1'; vrefused "mutant: past-end refuses" mutate-invalid
    mut t7 'mod.sh::'; vrefused "mutant: empty refuses" mutate-invalid
    mut t8 'mod.sh::echo new::+31'; vrefused "mutant: an offset above 30 refuses" mutate-invalid
    mut t9 'mod.sh::echo keep'; vrefused "mutant: text outside the new-side hunk refuses" mutate-invalid
    mut t10 'blk.sh::fi'; vrefused "mutant: text on a block keyword refuses" mutate-invalid
    mut t11 'syn.sh::if true; then'; vrefused "mutant: text breaks syntax refuses" mutate-invalid
    mkdir -p "$SUITE/awklog"
    printf '#!/usr/bin/env bash\ncase "$*" in *mutate-resolve*) echo called >> "%s/awk.log" ;; esac\nexec %s "$@"\n' "$SUITE/awklog" "$(command -v awk)" > "$SUITE/awklog/awk"; chmod +x "$SUITE/awklog/awk"
    rm -f "$SUITE/awklog/awk.log"
    PATH="$SUITE/awklog:$PATH" mut t12 'link.sh::echo new'
    if [ ! -e "$SUITE/awklog/awk.log" ]; then vrefused "mutant: text on a symlink refuses before the resolver" mutate-invalid; else bad "mutant: text on a symlink refuses before the resolver (awk ran)"; fi
    mut t13 'mod.sh:2'; mut_ok "mutant: the line form of the same target still works"

    seed
    printf 'set -u\nnames=two\necho "$names"\n' > "$FIX/names.sh"
    printf 'say() { echo two; }\n' > "$FIX/fn.sh"
    printf '. ./fn.sh\nsay\n' > "$FIX/use.sh"
    printf 'echo two\n' > "$FIX/plain.sh"
    printf 'const names = "two";\nconsole.log(names);\n' > "$FIX/names.mjs"
    set_driver '# mutate: names.sh::names=two
# mutate-with: names=other
out="$(bash names.sh 2>&1) $(bash use.sh 2>&1) $(bash plain.sh 2>&1) $(node names.mjs 2>&1)"; echo "$out"
case "$out" in *two*two*two*two*) echo "EVIDENCE-CLAIM holds" ;; *) echo "EVIDENCE-CLAIM fails: a line is gone"; exit 1 ;; esac'
    mut c1 'names.sh:2'; vrefused "13674 an unset variable in the script is a crash, not a proof" 'mutant-crashed names.sh:2: .*unbound variable'
    mut c2 'use.sh::. ./fn.sh'; vrefused "13674 a command that is no longer found is a crash" 'mutant-crashed use.sh:1: .*command not found'
    mut c3 'names.mjs:1'; vrefused "13674 a name that is no longer defined is a crash" 'mutant-crashed names.mjs:1: ReferenceError'
    mut c4 'plain.sh:1'; mut_ok "13674 a check that noticed the missing line is accepted"
    mut c5 'names.sh::names=two'
    if [ "$RC" -eq 0 ] && grep -qF 'EVIDENCE-MUTANT names.sh:2 replaced with: names=other' <<<"$ROUT" && grep -q 'other' "$OUTD/transcript.txt"; then pass "13674 the driver's replacement line is used and shown"; else bad "13674 replacement line (rc=$RC; got: $ROUT)"; fi
    set_driver 'out="$(bash plain.sh 2>&1)"; [ "$out" != two ] || { echo "EVIDENCE-CLAIM holds"; exit 0; }
printf "\033[1;35mNameError\033[0m: \033[35mname x is not defined\033[0m\n"; echo "EVIDENCE-CLAIM fails: a line is gone"; exit 1'
    mut c7 'plain.sh:1'; vrefused "13674 a crash printed in colour is still a crash" 'mutant-crashed plain.sh:1: NameError: name x is not defined'
    set_driver 'out="$(bash plain.sh 2>&1)"; [ "$out" != two ] || { echo "EVIDENCE-CLAIM holds"; exit 0; }
bash -c "eval \"echo \\\"\"" 2>&1; echo "EVIDENCE-CLAIM fails: a line is gone"; exit 1'
    mut c9 'plain.sh:1'; vrefused "13674 an unfinished expression is a crash" 'mutant-crashed plain.sh:1: .*unexpected EOF'
    set_driver 'out="$(bash plain.sh 2>&1)"; [ "$out" != two ] || { echo "EVIDENCE-CLAIM holds"; exit 0; }
bash "$PWD/gone.sh" 2>&1; printf "%s/x.sh: line 1: say: command not found\n" "$PWD"; echo "EVIDENCE-CLAIM fails: a line is gone"; exit 1'
    mut c10 'plain.sh:1'; vrefused "13674 the refusal does not show the working folder" 'mutant-crashed plain.sh:1: <repo>/x.sh: line 1: say: command not found'
    set_driver 'out="$(bash plain.sh 2>&1)"; [ "$out" != two ] || { echo "EVIDENCE-CLAIM holds"; exit 0; }
echo "x.sh: line 1: pid12345: command not found"; echo "EVIDENCE-CLAIM fails: a line is gone"; exit 1'
    mut c11 'plain.sh:1'; vrefused "13674 the refusal hides what the recording hides" 'mutant-crashed plain.sh:1: .*\[pid\]'
    set_driver '# verify: refactor
# mutate: plain.sh:1
# mutate: plain.sh::echo two
out="$(bash plain.sh 2>&1)"; [ "$out" != two ] || { echo "EVIDENCE-CLAIM holds"; exit 0; }
echo "EVIDENCE-CLAIM fails: a line is gone"; exit 1'
    mut c12 'plain.sh:1'; vrefused "13674 a number and a text that name one line are one target" 'header-invalid mutate'
    printf '. ./fn.sh\nsay\n' > "$FIX/posix.sh"
    set_driver 'out="$(dash posix.sh 2>&1)"; echo "$out"; [ "$out" != two ] || { echo "EVIDENCE-CLAIM holds"; exit 0; }
echo "EVIDENCE-CLAIM fails: a line is gone"; exit 1'
    mut c8 'posix.sh::. ./fn.sh'; vrefused "13674 a command dash no longer finds is a crash" 'mutant-crashed posix.sh:1: .*say: not found'

    shm=""
    for m in $(findmnt -rn -t tmpfs -o TARGET 2>/dev/null); do
        case "$m" in */shm) [ -w "$m" ] && shm="$m" ;; esac
    done
    V20=""
    [ -z "$shm" ] || V20="$shm/rv20.$$"
    [ -z "$V20" ] || mkdir "$V20" || V20=""
    if [ -n "$V20" ]; then
        mkdir -p "$SUITE/v20bin"
        printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" >> "%s/bwrap.argv"\nexec /usr/bin/bwrap "$@"\n' "$SUITE" > "$SUITE/v20bin/bwrap"; chmod +x "$SUITE/v20bin/bwrap"
        argv_has_pair() { awk -v want="$1" 'prev == "--tmpfs" && $0 == want { f = 1 } { prev = $0 } END { exit f ? 0 : 1 }' "$SUITE/bwrap.argv"; }
        v20_shim() {
            sed 's|^    for d in $dirs; do$|    command -v "$1" \&\& return 0\n&|' "$FIX/scripts/evidence/record.sh" > "$SUITE/v20rec" && cp "$SUITE/v20rec" "$FIX/scripts/evidence/record.sh"
            fg add -A && fg commit -q -m shimmed
        }
        v20_rec() {
            rm -f "$SUITE/bwrap.argv"
            outd v20; ROUT="$(PATH="$SUITE/v20bin:$PATH" bash "$1/scripts/evidence/record.sh" --mode verify --ticket TEST-1 --side after --ref "$HEAD_SHA" --driver-ref "$HEAD_SHA" --expect holds --out "$OUTD" --pin-ref HEAD 2>&1)"; RC=$?
        }
        KEEPFIX="$FIX"
        FIX="$V20/repo"; build_fixture; set_driver "$BOTH"; v20_shim
        fg worktree add -q --detach "$V20/wt" HEAD
        v20_rec "$V20/wt"
        if [ "$RC" -eq 0 ] && argv_has_pair "$V20/wt" && argv_has_pair "$V20/repo"; then pass "(R-v20) a checkout outside the masked prefixes and its git dir parent are masked"; else bad "(R-v20) outside (rc=$RC; got: $ROUT)"; fi
        FIX="$KEEPFIX"; build_fixture; set_driver "$BOTH"; v20_shim
        v20_rec "$FIX"
        if [ "$RC" -eq 0 ] && [ -s "$SUITE/bwrap.argv" ] && ! argv_has_pair "$FIX"; then pass "(R-v20) a checkout under the home mask gets no extra pair"; else bad "(R-v20) inside (rc=$RC; got: $ROUT)"; fi
        rm -rf "$V20"
    else
        skip "(R-v20) no writable tmpfs outside the masked prefixes"
    fi
else
    skip "rows (R-v4), (R-v5), (R-v13), (R-v17), (R-v20): sandbox or capture tool missing"
fi

if [ "${EVIDENCE_LIVE:-}" = 1 ]; then
    seed
    set_driver '. ./lib.sh
if [ ! -e head-marker.txt ]; then echo "EVIDENCE-CLAIM fails: fixture"; exit 1; fi
echo "EVIDENCE-CLAIM holds"'
    outd lv1; vrec before fails; rb=$RC; rbo="$ROUT"
    outd lv1a; vrec after holds
    if [ "$rb" -eq 0 ] && [ "$RC" -eq 0 ] && grep -qx 'lib.sh' "$OUTD/opened.txt" && grep -q '"mode": "verify"' "$OUTD/side.json" && grep -q '"opened_sha256": "[0-9a-f]\{64\}"' "$OUTD/side.json" && grep -q '"tools": \[\]' "$OUTD/side.json"; then pass "(R-v1) a verify pair matches, traces the sourced file and stamps mode verify"; else bad "(R-v1) rc=$rb/$RC $rbo $ROUT"; fi
    outd lv1b; vrec after fails
    if [ "$RC" -eq 1 ] && grep -q 'EVIDENCE-REFUSED claim-mismatch' <<<"$ROUT"; then pass "(R-v1) a differing claim is claim-mismatch, exit 1"; else bad "(R-v1) mismatch rc=$RC $ROUT"; fi
    if grep -q '^record: claim line read: EVIDENCE-CLAIM ' <<<"$ROUT"; then pass "14558 (R-v1) a verify mismatch shows the claim line"; else bad "14558 (R-v1) no claim line: $ROUT"; fi

    primary="$(dirname "$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)")"
    printf 'canary-home\n' > "$SUITE/home-canary"
    printf 'SENTINEL=dummy\n' > "$SUITE/sentinel-checkout.cfg"
    python3 -I -c 'import socket,time
s=socket.socket(); s.bind(("127.0.0.1",0)); s.listen(8)
print(s.getsockname()[1], flush=True); time.sleep(300)' > "$SUITE/port" &
    lpid=$!
    n=0; while [ ! -s "$SUITE/port" ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
    port="$(cat "$SUITE/port")"
    probes="P=''; for x in $(pieces "$primary/"); do P=\"\$P\$x\"; done
S=''; for x in $(pieces "$SUITE/"); do S=\"\$S\$x\"; done
E=\"\$P\"'.e''nv'
busctl --user list >/dev/null 2>&1 && echo 'BUSCTL: open;' || echo 'BUSCTL: shut;'
python3 -I -c 'import os,socket; socket.socket(socket.AF_UNIX).connect(\"/r\"+\"un/us\"+\"er/%d/bus\" % os.getuid())' >/dev/null 2>&1 && echo 'SOCK: open;' || echo 'SOCK: shut;'
[ -r \"\$E\" ] && echo 'REAL: readable;' || echo 'REAL: unreadable;'
[ -r \"\${S}sentinel-checkout.cfg\" ] && echo 'SENT: readable;' || echo 'SENT: unreadable;'
cat \"\${S}home-canary\" >/dev/null 2>&1 && echo 'HOMEF: readable;' || echo 'HOMEF: unreadable;'
(exec 3<>/dev/tcp/127.0.0.1/$port) 2>/dev/null && echo 'TCP: open;' || echo 'TCP: shut;'"
    host="$(bash -c "$probes" 2>&1)"
    seed
    set_driver "$probes
echo 'EVIDENCE-CLAIM holds'"
    outd lv2; vrec after holds
    kill "$lpid" 2>/dev/null; wait "$lpid" 2>/dev/null
    inside="$(cat "$OUTD/transcript.txt" 2>/dev/null)"
    got_host="$(printf '%s\n' "$host" | grep -v '^REAL:' | tr '\n' ' ')"
    got_in="$(printf '%s\n' "$inside" | grep -E '^(BUSCTL|SOCK|SENT|HOMEF|TCP):' | tr '\n' ' ')"
    if [ "$got_host" = "BUSCTL: open; SOCK: open; SENT: readable; HOMEF: readable; TCP: open; " ] && [ "$got_in" = "BUSCTL: shut; SOCK: shut; SENT: unreadable; HOMEF: unreadable; TCP: shut; " ]; then pass "(R-v2) the bus, a sentinel file, a home file and host loopback are reachable on the host and not inside"; else bad "(R-v2) host: $got_host inside: $got_in ($ROUT)"; fi
    if grep -qx 'REAL: readable;' <<<"$host"; then
        if grep -qx 'REAL: unreadable;' <<<"$inside"; then pass "(R-v2) the primary checkout's real env file is unreadable inside"; else bad "(R-v2) primary env file inside"; fi
    else
        skip "(R-v2) the primary checkout has no env file"
    fi

    if command -v bun >/dev/null 2>&1; then
        seed
        set_driver '# tools: bun
echo "BUN=$(bun --version)"
echo "EVIDENCE-CLAIM holds"'
        outd lv3; vrec after holds
        if [ "$RC" -eq 0 ] && grep -q '^BUN=[0-9]' "$OUTD/transcript.txt" && grep -q '"bun"' "$OUTD/side.json"; then pass "(R-v3) # tools: bun puts bun on the sandbox PATH"; else bad "(R-v3) rc=$RC $ROUT $(cat "$OUTD/transcript.txt" 2>/dev/null)"; fi
    else
        skip "(R-v3) # tools: bun: no bun"
    fi

    seed
    set_driver 'for i in 1 2; do find . -type f >/dev/null; grep -r zzzznomatch . >/dev/null; done
echo "EVIDENCE-CLAIM holds"'
    outd lv6; vrec after holds
    if [ "$RC" -eq 0 ] && [ "$(wc -l < "$OUTD/opened.txt")" -eq "$(fg ls-files | wc -l)" ]; then pass "(R-v6) find and grep -r over the tree give a complete trace"; else bad "(R-v6) rc=$RC $ROUT"; fi

    seed
    set_driver 'echo "FS=$(stat -f -c %T "$TMPDIR")"
echo "EVIDENCE-CLAIM holds"'
    ram_tmp=""
    command -v findmnt >/dev/null 2>&1 && ram_tmp="$(findmnt -rn -t tmpfs -o TARGET 2>/dev/null | head -n 1)"
    if [ -n "$ram_tmp" ]; then
        outd lv7; ROUT="$(env -u EVIDENCE_RUN_DIR TMPDIR="$ram_tmp" HIMMEL_TMP_ROOT="$SUITE/v7root" bash "$FIX/scripts/evidence/record.sh" --mode verify --ticket TEST-1 --side after --ref "$HEAD_SHA" --driver-ref "$HEAD_SHA" --expect holds --out "$OUTD" --pin-ref HEAD 2>&1)"; RC=$?
        if [ "$RC" -eq 0 ] && [ -d "$SUITE/v7root/evidence" ] && grep -q '^FS=' "$OUTD/transcript.txt" && ! grep -qE '^FS=(tmpfs|ramfs)' "$OUTD/transcript.txt"; then pass "(R-v7) a tmpfs TMPDIR never hosts a verify side"; else bad "(R-v7) rc=$RC $ROUT"; fi
    else
        skip "(R-v7) no tmpfs mount"
    fi

    seed
    set_driver 'sleep 31338; echo "EVIDENCE-CLAIM holds"'
    outd lv18; EVIDENCE_TIMEOUT=2 vrec before fails
    vrefused "(R-v18) a Before side that times out is exit 2" timeout
    set_driver 'yes aaaaaaaaaaaaaaaa | head -c 11534336'
    outd lv18b; vrec before fails
    vrefused "(R-v18) a Before side that floods output is exit 2" output-cap

    if [ "$media_ok" -eq 1 ]; then
        ffmpeg -v error -y -f lavfi -i color=c=blue:s=1920x1080:d=1 -c:v libx264 -pix_fmt yuv420p -movflags +faststart "$SUITE/p.mp4"
        head -c "$(($(wc -c < "$SUITE/p.mp4") / 2))" "$SUITE/p.mp4" > "$SUITE/trunc.mp4"
        fg update-ref refs/remotes/origin/main "$HEAD_SHA"
        OUT="$(bash "$FIX/scripts/evidence/record.sh" --probe "$SUITE/p.mp4" 2>&1)"; RC=$?
        if [ "$RC" -eq 0 ] && [ "$OUT" = 1920x1080 ]; then pass "(R-v16) --probe prints the size of an MP4"; else bad "(R-v16) good (rc=$RC; got: $OUT)"; fi
        OUT="$(bash "$FIX/scripts/evidence/record.sh" --probe "$SUITE/trunc.mp4" 2>&1)"; RC=$?
        if [ "$RC" -eq 2 ] && grep -q '^EVIDENCE-REFUSED probe-failed' <<<"$OUT"; then pass "(R-v16) --probe refuses a truncated file"; else bad "(R-v16) truncated (rc=$RC; got: $OUT)"; fi
    else
        skip "(R-v16) media-tool-missing"
    fi
else
    skip "rows (R-v1)-(R-v3), (R-v6), (R-v7), (R-v16), (R-v18) live (EVIDENCE_LIVE unset)"
fi

mkdata() {
    local n="${1:-7}" url="${2:-https://github.com/fixture-org/fixture-repo/pull/7}" cross="${3:-false}"
    printf '{"number":%s,"url":"%s","state":"OPEN","isCrossRepository":%s,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null}\n' "$n" "$url" "$cross" "$BASE_SHA" "$HEAD_SHA" > "$SUITE/data.json"
}
drec() {
    local side="$1" tk="${TK:-TEST-1}" r; shift
    r="$HEAD_SHA"; [ "$side" = before ] && r="$BASE_SHA"
    [ -z "${REF:-}" ] || r="$REF"
    ROUT="$(bash "$FIX/scripts/evidence/record.sh" --mode pr --ticket "$tk" --side "$side" --ref "$r" --driver-ref "$HEAD_SHA" --pr 7 --slug fixture-org/fixture-repo --out "$OUTD" "$@" 2>&1)"; RC=$?
}
dfix() {
    build_fixture
    sed -i.bak 's|for g in /usr/bin/gh /usr/local/bin/gh /bin/gh; do|for g in; do|' "$FIX/scripts/evidence/record.sh"
    rm -f "$FIX/scripts/evidence/record.sh.bak"
    set_driver "$BOTH"
    mkdata
}
reason() {
    if [ "$RC" -eq 2 ] && printf '%s\n' "$ROUT" | grep -qx "EVIDENCE-REFUSED $2" && no_out; then pass "$1"; else bad "$1 (rc=$RC, wanted $2; got: $(printf '%s' "$ROUT" | head -3 | tr '\n' '|'))"; fi
}
usage_row() {
    if [ "$RC" -eq 2 ] && grep -qi '^usage' <<<"$ROUT" && no_out; then pass "$1"; else bad "$1 (rc=$RC, wanted a usage error; got: $(printf '%s' "$ROUT" | head -3 | tr '\n' '|'))"; fi
}
dfix
printf 'Google Compute Engine\n' > "$SUITE/machine"
printf 'Some Other Computer\n' > "$SUITE/machine-other"
: > "$SUITE/machine-empty"
on=(--pr-data "$SUITE/data.json" --pin-ref HEAD --test-machine "$SUITE/machine" --no-media)
for m in machine-other machine-empty machine-missing; do
    outd m1; drec after --pr-data "$SUITE/data.json" --pin-ref HEAD --test-machine "$SUITE/$m" --no-media
    reason "14011 another machine, or none that says its name, is refused before the driver starts ($m)" machine-not-rented
    TK=TEST-2; outd m2; drec after --pr-data "$SUITE/data.json" --pin-ref HEAD --test-machine "$SUITE/$m" --no-media; TK=""
    reason "14011 the refused machine never reads the proof script ($m)" machine-not-rented
done
outd m3; drec after --pr-data "$SUITE/data.json" --test-machine "$SUITE/machine" --no-media
usage_row "14011 --test-machine without --pin-ref is a usage error"
outd u1; drec after "${on[@]}" --test-gh "$GHF"
usage_row "14011 the data file with --test-gh is a usage error"
outd u2; drec after "${on[@]}" --no-sandbox
usage_row "14011 the data file with --no-sandbox is a usage error"
ROUT="$(bash "$FIX/scripts/evidence/record.sh" --mode proof --ticket TEST-1 --side after --ref "$HEAD_SHA" --driver-ref "$HEAD_SHA" --pr 7 --slug fixture-org/fixture-repo --out "$OUTD" "${on[@]}" 2>&1)"; RC=$?
usage_row "14011 the data file with another mode is a usage error"
for v in number repository fork field nojson; do
    mkdata
    case "$v" in
        number) mkdata 8 ;;
        repository) mkdata 7 https://github.com/fixture-org/fixture-other/pull/7 ;;
        fork) mkdata 7 https://github.com/fixture-org/fixture-repo/pull/7 true ;;
        field) printf '{"number":7,"url":"https://github.com/fixture-org/fixture-repo/pull/7","state":"OPEN","isCrossRepository":false,"headRefOid":"%s","mergeCommit":null}\n' "$HEAD_SHA" > "$SUITE/data.json" ;;
        nojson) printf 'not json\n' > "$SUITE/data.json" ;;
    esac
    want=pr-metadata-unavailable; [ "$v" != fork ] || want=fork-pr
    outd "d-$v"; drec after "${on[@]}"
    reason "14011 data file of another number, another repository, a fork, a missing field, no JSON: refused ($v)" "$want"
done
mkdata
REF="$HEAD_SHA"; outd r1; drec before "${on[@]}"
reason "14011 before is not the file's base: ref-mismatch" ref-mismatch
REF="$BASE_SHA"; outd r2; drec after "${on[@]}"
reason "14011 after is not the file's head: ref-mismatch" ref-mismatch
REF=""
if [ "$sb_ok" -eq 1 ] && [ "$gl_ok" -eq 1 ]; then
    okn=0
    for s in before after; do
        outd "g-$s"; drec "$s" "${on[@]}"
        if [ "$RC" -eq 0 ] && grep -q '"recorded_on": "google"' "$OUTD/side.json" && grep -qF "\"pr_data_sha256\": \"$(sha256sum "$SUITE/data.json" | cut -d' ' -f1)\"" "$OUTD/side.json"; then okn=$((okn + 1)); fi
    done
    [ "$okn" -eq 2 ] && pass "14011 no gh to be found, data file given: both halves are recorded and name the machine" || bad "14011 no gh, data file given (rc=$RC, halves=$okn; got: $(printf '%s' "$ROUT" | head -3 | tr '\n' '|'))"
else
    skip "14011 no gh to be found, data file given: both halves are recorded and name the machine (no real sandbox)"
fi
BN=0123456789abcdef0123456789abcdef
if [ "$(uname -s)" = Linux ]; then
    mkdata
    boat=(--pr-data "$SUITE/data.json" --boat-number "$BN" --pin-ref HEAD --no-media)
    for m in machine machine-other; do
        outd b1; drec after "${boat[@]}" --test-machine "$SUITE/$m"
        reason "14032 R1 a number on a machine that has a description file is refused ($m)" machine-not-rented
    done
    mkdata 7 https://github.com/fixture-org/fixture-repo/pull/7 true
    outd b2; drec after "${boat[@]}" --test-machine "$SUITE/machine-missing"
    reason "14032 R2 a number and no description file: the machine is accepted, the data is read next (fork)" fork-pr
    mkdata
    if [ "$sb_ok" -eq 1 ] && [ "$gl_ok" -eq 1 ]; then
        okn=0
        for s in before after; do
            outd "b-$s"; drec "$s" "${boat[@]}" --test-machine "$SUITE/machine-missing"
            if [ "$RC" -eq 0 ] && grep -q '"recorded_on": "boat"' "$OUTD/side.json" && grep -q "\"boat_number\": \"$BN\"" "$OUTD/side.json"; then okn=$((okn + 1)); fi
        done
        [ "$okn" -eq 2 ] && pass "14032 R2 both halves name Boat and the number" || bad "14032 R2 halves on Boat (rc=$RC, halves=$okn; got: $(printf '%s' "$ROUT" | head -3 | tr '\n' '|'))"
    else
        skip "14032 R2 both halves name Boat and the number (no real sandbox)"
    fi
    if [ "$sb_ok" -eq 1 ] && [ "$gl_ok" -eq 1 ]; then
        outd b4; drec after "${boat[@]}" --place instabox --test-machine "$SUITE/machine-missing"
        [ "$RC" -eq 0 ] && grep -q '"recorded_on": "instabox"' "$OUTD/side.json" && pass "14032 R4 the named service is in the side" || bad "14032 R4 (rc=$RC; got: $(printf '%s' "$ROUT" | head -3 | tr '\n' '|'))"
    else
        skip "14032 R4 the named service is in the side (no real sandbox)"
    fi
    outd b3; drec after "${boat[@]}" --place elsewhere --test-machine "$SUITE/machine-missing"
    usage_row "14032 R4 another service name is a usage error"
    outd b3; drec after "${boat[@]}" --place "" --test-machine "$SUITE/machine-missing"
    usage_row "14032 R4 an empty service name is a usage error"
    outd b3; drec after --pr-data "$SUITE/data.json" --place instabox --pin-ref HEAD --test-machine "$SUITE/machine-missing" --no-media
    usage_row "14032 R4 a service without a number is a usage error"
    outd b3; drec after --boat-number "$BN" --pin-ref HEAD --no-media
    usage_row "14032 R3 a number without the data file is a usage error"
    for v in 0123 "${BN}0" 0123456789ABCDEF0123456789ABCDEF; do
        outd b3; drec after --pr-data "$SUITE/data.json" --boat-number "$v" --pin-ref HEAD --test-machine "$SUITE/machine-missing" --no-media
        usage_row "14032 R3 a number in another form is a usage error ($v)"
    done
    outd b3; drec after "${boat[@]}" --test-machine "$SUITE/machine-missing" --no-sandbox
    usage_row "14032 R3 a number with --no-sandbox is a usage error"
fi
build_fixture
set_driver "$BOTH"
outd k; rec after --no-sandbox --no-media
keys="$(node -e 'process.stdout.write(Object.keys(JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8"))).join(" "))' "$OUTD/side.json" 2>/dev/null)"
[ "$keys" = "schema mode side recorded_at ref driver_path driver_blob not_shown exit claim duration_ms size sandbox toolchain test stable text_hashes tools platform files" ] && pass "14011 without the option side.json has the same keys as before" || bad "14011 side.json keys (rc=$RC; got: $keys)"

if [ "${EVIDENCE_LIVE:-}" = 1 ]; then
    build_fixture
    set_driver "$BOTH"
    outd y
    unset EVIDENCE_CHROMIUM EVIDENCE_FFMPEG
    rec after
    export EVIDENCE_CHROMIUM="$BIN/chromium" EVIDENCE_FFMPEG="$BIN/ffmpeg"
    chunks="$(node -e 'const b = require("node:fs").readFileSync(process.argv[1]); const t = []; for (let p = 8; p + 8 <= b.length; p += 12 + b.readUInt32BE(p)) t.push(b.subarray(p + 4, p + 8).toString("latin1")); const w = b.readUInt32BE(16), h = b.readUInt32BE(20); process.stdout.write(`${[...new Set(t)].join(" ")} ${w}x${h}`);' "$OUTD/screenshot.png" 2>/dev/null)"
    probe="$(ffprobe -v error -show_entries stream=codec_name,width,height -show_entries format_tags:stream_tags -of default=nw=1 "$OUTD/recording.mp4" 2>/dev/null)"
    tags_ok=1
    for k in $(printf '%s\n' "$probe" | grep '^TAG:' | cut -d: -f2 | cut -d= -f1); do case "$k" in major_brand|minor_version|compatible_brands|language|handler_name|vendor_id) ;; *) tags_ok=0 ;; esac; done
    if [ "$RC" -eq 0 ] && [ "$chunks" = "IHDR IDAT IEND 1920x1080" ] && printf '%s\n' "$probe" | grep -q 'codec_name=h264' && printf '%s\n' "$probe" | grep -q 'width=1920' && [ "$tags_ok" -eq 1 ]; then pass "(y) live: a sandboxed run gives a 1920x1080 PNG and an h264 MP4 whose tags pass gate check (k)"; else bad "(y) live (rc=$RC chunks=$chunks tags_ok=$tags_ok; got: $ROUT)"; fi
else
    skip "(y) live (EVIDENCE_LIVE unset)"
fi

sentinel_want="$(date -d '2020-01-02 03:04:00' +%s)" # gnu-ok: Linux-only suite
[ "$(stat -c %Y "$HOME/himmel_tmp/evidence/.sentinel")" = "$sentinel_want" ] && [ "$(stat -c %Y "$HOME/himmel_tmp/evidence")" = "$sentinel_want" ] && pass "fixture sentinel mtime is intact" || bad "fixture sentinel mtime changed"
[ ! -e "$HOME/.himmel/state/evidence" ] && pass "no state dir was created" || bad "state dir created"
left="$(find "$EVIDENCE_RUN_DIR" "$HOME/himmel_tmp" -maxdepth 2 -name 'himmel-evidence.*' 2>/dev/null)"
[ -z "$left" ] && pass "no himmel-evidence.* dir survives in the fixture roots" || bad "fixture run dirs survive"
now_runs=""
[ -d "$tmp_home_dir" ] && now_runs="$(find "$tmp_home_dir" -maxdepth 1 -name 'himmel-evidence.*' | sed 's|.*/||' | sort)"
new_runs="$(printf '%s\n' "$now_runs" | grep -vxF -f <(printf '%s\n' "$baseline_runs" "") || true)"
[ -z "$new_runs" ] && pass "this suite left no new himmel-evidence.* dir under the real temp root" || bad "new himmel-evidence.* dirs survive"
if git -C "$ROOT" rev-parse -q --verify origin/main >/dev/null 2>&1; then
    bash "$ROOT/scripts/lint/check-no-tmp-literal.sh" --range origin/main >/dev/null 2>&1 && pass "check-no-tmp-literal passes against origin/main" || bad "check-no-tmp-literal failed"
else
    skip "check-no-tmp-literal (no origin/main ref)"
fi

printf '%s passed, %s failed, %s skipped\n' "$P" "$FAILN" "$SKIPN"
[ "$FAILN" -eq 0 ] && [ "$P" -gt 1 ]
