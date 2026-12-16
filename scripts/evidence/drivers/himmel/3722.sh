#!/usr/bin/env bash
# evidence: wrap-subtree-check.sh reads macOS BSD ps rows (left-padded columns, MM:SS, HH:MM:SS and DD-HH:MM:SS etimes, caffeinate keep-awake) as CLOSABLE or WITHHELD like procps rows, and its platform guard no longer says Linux-only.
# not-shown: a run against the live stock macOS /bin/ps on a Mac, and the Linux-only /proc/<pid>/cwd marketplace-refresh exemption, which stays unavailable on macOS
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

sut=scripts/handover/wrap-subtree-check.sh
suite=scripts/handover/test-wrap-subtree-check.sh
[ -f "$sut" ] && [ -f "$suite" ] || fail "wrap-subtree-check.sh or its suite is missing"

w="$(mktemp -d "${TMPDIR:?}/ev-3722.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir "$w/bin"
cat > "$w/bin/ps" <<'STUB'
#!/usr/bin/env bash
cat "$PS_FIXTURE" # read-sink-ok: hermetic ps stub, the driver sets PS_FIXTURE to its own scratch file
STUB
chmod +x "$w/bin/ps"

cat > "$w/bsd.txt" <<'FIX'
    1     0 01-20:20:33 /sbin/launchd
 5000     1    05:00:00 /Users/u/.local/bin/claude --model claude-sonnet-5-5
 5001  5000    05:00:00 caffeinate -i -w 5000
 5003  5000    04:59:50 /bin/zsh -c source /Users/u/.claude/shell-snapshots/snapshot-zsh-1-a.sh && eval 'bash scripts/handover/wrap-subtree-check.sh'
 5004  5003       00:00 bash check.sh
FIX

run() { PATH="$w/bin:$PATH" PS_FIXTURE="$w/bsd.txt" WRAP_SUBTREE_SELF=5004 bash "$sut" 5000 2>&1; }

echo "== BSD-shaped table, nothing live"
out="$(run)"; rc=$?
echo "$out" | head -2 | sed 's/^/  /'
[ "$rc" = 0 ] || fail "clean BSD table gave rc $rc, expected 0"
case "$out" in *"CLOSABLE: no non-harness process under claude pid 5000 (1 harness-owned children ignored)"*) ;; *) fail "caffeinate was not ignored on the BSD table" ;; esac

echo "== BSD-shaped table, a worker sleep with a DD-HH:MM:SS etime"
printf ' 5100  5000 03-04:05:06 sleep 600\n' >> "$w/bsd.txt"
out="$(run)"; rc=$?
echo "$out" | grep 'pid=5100' | sed 's/^/  /'
[ "$rc" = 1 ] || fail "BSD table with a live child gave rc $rc, expected 1"
case "$out" in *"pid=5100 ppid=5000 etime=03-04:05:06 cmd=sleep 600"*) ;; *) fail "the BSD etime row was not reported" ;; esac

echo "== platform guard"
guard="$(grep -A3 '^# PLATFORM GUARD' "$sut")"
echo "$guard" | head -2 | sed 's/^/  /'
case "$guard" in *"Linux-only (procps ps)."*) fail "the guard still says Linux-only" ;; esac
case "$guard" in *macOS*BSD*|*BSD*macOS*|*"macOS /bin/ps"*) ;; *) fail "the guard does not name macOS BSD ps" ;; esac

echo "== suite carries BSD rows"
disk="$(mktemp -d "$PWD/.ev-3722.XXXXXX")" || fail "no disk scratch directory" # prim-ok: the sandbox temp dirs are RAM-backed, which the suite's owed rows refuse
trap 'rm -rf "$w" "$disk"' EXIT
res="$(HIMMEL_TMP_ROOT="$disk" bash "$suite" 2>&1)"; src=$?
echo "$res" | tail -1 | sed 's/^/  /'
[ "$src" = 0 ] || fail "the suite fails"
[ "$(echo "$res" | grep -c '^ok - bsd-ps fixture')" -ge 5 ] || fail "the suite has no BSD ps rows"
echo "EVIDENCE-CLAIM holds"
