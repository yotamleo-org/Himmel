#!/usr/bin/env bash
# selector: tree-scan
# Tests for scripts/lib/subagent-caps.sh and the launch paths that use it:
# every claude session himmel launches starts with
# CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=2 and CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS=20,
# and a Haiku session starts with the Agent tool disallowed.
# Usage: bash scripts/lib/test-subagent-caps.sh
# Platform guard: any POSIX bash 3.2+; the HEADED cases stub konsole and
# pgrep, so they run on Linux and macOS alike (HEADED_ARM_UNAME=Linux).
# shellcheck disable=SC2016  # single-quoted fixture scripts and source text, expanded later or never
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
LIB="$HERE/subagent-caps.sh"
LAUNCHER="$ROOT/scripts/lanes/worker-claude-launcher.sh"

. "$HERE/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$3] got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "missing [$3] in: $(printf '%s' "$2" | head -c 300)" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1" "unexpected [$3] in: $2" ;; *) ok "$1" ;; esac; }

DEPTH="CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=2"
CONC="CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS=20"
BACK="CLAUDE_CODE_SUBAGENT_MODEL=sonnet CLAUDE_CODE_SUBAGENT_EFFORT=medium"
TROOT="$TMP/troot"
export HIMMEL_TMP_ROOT="$TROOT"
SESS="TMPDIR=$TROOT/session."
CCTMP="CLAUDE_CODE_TMPDIR=/tmp"

echo "=== 1. helper ==="
# shellcheck source=subagent-caps.sh
. "$LIB"
check "helper: SUBAGENT_CAPS_ENV starts with the two caps" "${SUBAGENT_CAPS_ENV[0]} ${SUBAGENT_CAPS_ENV[1]}" "$DEPTH $CONC"
check "helper: the third and fourth pairs are the two helper backstops" "${SUBAGENT_CAPS_ENV[2]-} ${SUBAGENT_CAPS_ENV[3]-}" "CLAUDE_CODE_SUBAGENT_MODEL=sonnet CLAUDE_CODE_SUBAGENT_EFFORT=medium"
lacks "helper: the caps array never holds the force switch" "${SUBAGENT_CAPS_ENV[*]}" "CLAUDE_CODE_SUBAGENT_MODEL_FORCE"
has "helper: the fifth pair is a session TMPDIR under the temp root" "${SUBAGENT_CAPS_ENV[4]-}" "$SESS"
check "helper: the sixth pair keeps claude's own scratch in /tmp" "${SUBAGENT_CAPS_ENV[5]-}" "$CCTMP"
sdir="${SUBAGENT_CAPS_ENV[4]#TMPDIR=}"
check "helper: the session dir exists, mode 700" "$(stat -c %a "$sdir" 2>/dev/null || stat -f %Lp "$sdir" 2>/dev/null)" "700"
got=$(TMPDIR="$sdir" bash -c '. "$1"; printf "%s" "${SUBAGENT_CAPS_ENV[4]}"' _ "$LIB")
check "helper: a launch line that already set a session dir keeps it" "$got" "TMPDIR=$sdir"
check "helper: that reuse makes no second session dir" "$(find "$TMP/troot" -mindepth 1 -maxdepth 1 -name 'session.*' | wc -l | tr -d ' ')" "1"
got=$(HIMMEL_TMP_ROOT="rel/root" bash -c '. "$1"; printf "%s" "${SUBAGENT_CAPS_ENV[*]}"' _ "$LIB")
check "helper: an unusable temp root adds no TMPDIR pair" "$got" "$DEPTH $CONC $BACK"
got=$(HIMMEL_TMP_ROOT="/" bash -c '. "$1"; printf "%s" "${SUBAGENT_CAPS_ENV[*]}"' _ "$LIB")
check "helper: a bare / temp root is unusable too" "$got" "$DEPTH $CONC $BACK"
for r in // /./ /tmp/../ /x/. /tmp /tmp/himmel /dev/shm/x ; do
    got=$(HIMMEL_TMP_FSTYPE_UNKNOWN=1 HIMMEL_TMP_ROOT="$r" bash -c '. "$1"; printf "%s" "${SUBAGENT_CAPS_ENV[*]}"' _ "$LIB")
    check "helper: the temp root $r is unusable" "$got" "$DEPTH $CONC $BACK"
done
if [ -d /dev/shm ]; then
    ln -s /dev/shm "$TMP/ramlink"
    got=$(HIMMEL_TMP_ROOT="$TMP/ramlink" bash -c '. "$1"; printf "%s" "${SUBAGENT_CAPS_ENV[*]}"' _ "$LIB")
    check "helper: a temp root that is a symlink into /dev/shm is unusable" "$got" "$DEPTH $CONC $BACK"
    got=$(HIMMEL_TMP_ROOT="$TMP/ramlink/not-yet" bash -c '. "$1"; printf "%s" "${SUBAGENT_CAPS_ENV[*]}"' _ "$LIB")
    check "helper: a missing temp root below a symlink into /dev/shm is unusable" "$got" "$DEPTH $CONC $BACK"
    HIMMEL_TMP_ROOT="$TMP/ramlink/not-yet" bash -c '. "$1"; himmel_tmp_root' _ "$HERE/himmel-tmp.sh" >/dev/null 2>&1
    check "helper: himmel_tmp_root itself refuses that root" "$?" "1"
else
    ok "helper: (no /dev/shm on this host: the symlink-into-RAM rows are skipped)"
fi
ln -s / "$TMP/rootlink"
got=$(HIMMEL_TMP_ROOT="$TMP/rootlink" bash -c '. "$1"; printf "%s" "${SUBAGENT_CAPS_ENV[*]}"' _ "$LIB")
check "helper: a temp root that is a symlink to / is unusable" "$got" "$DEPTH $CONC $BACK"
if [ "$(stat -f -c %T /tmp 2>/dev/null)" = tmpfs ]; then
    got=$(HIMMEL_TMP_ROOT=/tmp/himmel-caps-probe bash -c '. "$1"; printf "%s" "${SUBAGENT_CAPS_ENV[*]}"' _ "$LIB")
    check "helper: a temp root on the tmpfs /tmp is unusable" "$got" "$DEPTH $CONC $BACK"
fi
got=$(HIMMEL_TMP_ROOT="$TMP/diskroot" bash -c '. "$1"; himmel_tmp_root' _ "$HERE/himmel-tmp.sh")
check "helper: a disk temp root is usable" "$got" "$TMP/diskroot"
got=$(env -u CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH -u CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS \
    bash -c '. "$1"; subagent_caps_export; printf "%s %s" "$CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH" "$CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS"' _ "$LIB")
check "helper: subagent_caps_export exports 2 and 20" "$got" "2 20"

echo ""
echo "=== 2. worker-claude-launcher.sh ==="
STUB="$TMP/claude-stub"
cat > "$STUB" <<'EOF'
#!/usr/bin/env bash
env | grep -E '^(CLAUDE_CODE_MAX_|TMPDIR=|CLAUDE_CODE_TMPDIR=)' > "$STUB_OUT.env"
printf '%s\n' "$@" > "$STUB_OUT.argv"
EOF
chmod 755 "$STUB"
run_launcher() {
    local out="$1"; shift
    env -u CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH -u CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS \
        -u WORKER_SESSION_PROFILE_SETTINGS -u WORKER_SESSION_PROFILE_PREFACE -u WORKER_SESSION_PROFILE_MCP_CONFIG \
        -u WORKER_SESSION_PROFILE_NO_SETTING_SOURCES -u WORKER_SESSION_PROFILE_READINESS -u WORKER_SESSION_RENDER_ARGV \
        -u WORKER_SESSION_ID -u WORKER_SESSION_REMOTE_CONTROL \
        WORKER_SESSION_CLAUDE_BIN="$STUB" STUB_OUT="$out" bash "$LAUNCHER" "$@"
}
run_launcher "$TMP/w1" --model claude-sonnet-5-5 --autocompact auto -n W1 "load doc and continue"
w1env="$(cat "$TMP/w1.env" 2>/dev/null)"
has "worker: the session gets the spawn depth" "$w1env" "$DEPTH"
has "worker: the session gets the concurrency cap" "$w1env" "$CONC"
has "worker: the session's TMPDIR is under the temp root" "$w1env" "$SESS"
has "worker: the session keeps claude's own scratch in /tmp" "$w1env" "$CCTMP"
check "worker: a Sonnet argv reaches claude unchanged" "$(tr '\n' ' ' < "$TMP/w1.argv")" "--model claude-sonnet-5-5 --autocompact auto -n W1 load doc and continue "
run_launcher "$TMP/w2" --model haiku --autocompact auto -n W2 "load doc and continue"
check "worker: a Haiku argv reaches claude unchanged (G8: no Agent withdrawal)" \
    "$(tr '\n' ' ' < "$TMP/w2.argv")" "--model haiku --autocompact auto -n W2 load doc and continue "
has "worker: the Haiku session gets the caps too" "$(cat "$TMP/w2.env" 2>/dev/null)" "$DEPTH"
run_launcher "$TMP/w3" --model claude-haiku-5-5 -n W3 "load doc and continue"
lacks "worker: the full Haiku id keeps the Agent tool" "$(tr '\n' ' ' < "$TMP/w3.argv")" "--disallowedTools"

echo ""
echo "=== 5. every launch env line in a launch site carries the caps ==="
site_check() {
    grep -q 'lib/subagent-caps\.sh' "$1" || { echo "no source of lib/subagent-caps.sh"; return 1; }
    awk '
        { line[NR] = $0 }
        END {
            caps = "SUBAGENT_CAPS|subagent_caps"
            for (i = 1; i <= NR; i++) {
                if (line[i] ~ /^[[:space:]]*#/ || line[i] !~ /CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1/) continue
                if (line[i] ~ caps || line[i - 1] ~ caps || line[i + 1] ~ caps) continue
                print "line " i " sets the launch env without the caps"; bad = 1
            }
            exit bad
        }
    ' "$1"
}
SITES="scripts/handover/chief/chief.sh"
for s in $SITES; do
    why="$(site_check "$ROOT/$s")"; src=$?
    check "sites: $s sets the caps on every launch env line${why:+ ($why)}" "$src" "0"
done
lw="$(cat "$LAUNCHER")"
has "sites: worker-claude-launcher.sh sources the helper" "$lw" 'subagent-caps.sh'
FX="$TMP/fixture-site.sh"
printf '#!/usr/bin/env bash\nenv -u CLAUDE_PID CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 claude -n x "load doc"\n' > "$FX"
site_check "$FX" > /dev/null; check "sites: a fixture launch site without the helper FAILS the check" "$?" "1"
printf '#!/usr/bin/env bash\n. "$(dirname "$0")/../lib/subagent-caps.sh"\nenv -u CLAUDE_PID CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 "${SUBAGENT_CAPS_ENV[@]}" claude -n x "load doc"\n' > "$FX"
site_check "$FX" > /dev/null; check "sites: the same fixture with the helper passes (control)" "$?" "0"

echo ""
echo "=== 6. no launch site outside the known list ==="
HINT_ONLY="scripts/context-fill.sh scripts/himmel-doctor.sh"
found="$(git -C "$ROOT" grep -l 'CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1' -- scripts ':!**/test-*' ':!**/*.test.*' ':!**/fixtures/**' 2>/dev/null)"
[ -n "$found" ] || bad "new: git grep found no launch env line at all (the scan itself is broken)"
for f in $found; do
    case " $SITES $HINT_ONLY " in
        *" $f "*) ok "new: $f is a known launch site or hint-only" ;;
        *) bad "new: $f sets the launch env but is not a known launch site; wire scripts/lib/subagent-caps.sh into it and add it to SITES" ;;
    esac
done

echo ""
echo "=== 12917. a read-only source mints no session dir ==="
LROOT="$TMP/lroot"
before="$(find "$LROOT" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' ')"
got=$(HIMMEL_TMP_ROOT="$LROOT" SUBAGENT_CAPS_LAZY=1 bash -c '. "$1"; printf "%s" "${SUBAGENT_CAPS_ENV[4]#TMPDIR=}"' _ "$LIB")
check "lazy: no session dir is made on source" "$(find "$LROOT" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' ')" "$before"
has "lazy: the printed TMPDIR is still a session path under the root" "$got" "$LROOT/session."
made=$(HIMMEL_TMP_ROOT="$LROOT" SUBAGENT_CAPS_LAZY=1 bash -c '. "$1"; subagent_caps_prepare_launch; [ -d "${SUBAGENT_CAPS_ENV[4]#TMPDIR=}" ] && echo made' _ "$LIB")
check "lazy: prepare_launch makes the dir before a launch" "$made" "made"
made=$(HIMMEL_TMP_ROOT="$LROOT" SUBAGENT_CAPS_LAZY=1 bash -c '. "$1"; subagent_caps_export; [ -d "$TMPDIR" ] && echo made' _ "$LIB")
check "lazy: subagent_caps_export makes the dir it exports" "$made" "made"

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
