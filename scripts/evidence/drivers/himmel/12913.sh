#!/usr/bin/env bash
# evidence: the doctor reports the size of the Codex and Antigravity stores, warns naming the one past its limit, says "not present" for a missing one, caps its scan time and changes nothing on disk
# verify: feature
# mutate: scripts/himmel-doctor.sh::run_heavy C143 check_c143_agent_store_sizes
# not-shown: the real Codex and Antigravity folders on a station, which this driver never touches, and the history copy the remedy points to (https://man7.org/linux/man-pages/man1/du.1.html)
set -u

tree="$PWD"
fail() { echo "EVIDENCE-CLAIM fails: $*"; exit 1; }
[ -f "$tree/scripts/himmel-doctor.sh" ] || fail "no doctor in this checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-12913.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -r "$w"' EXIT
mkdir -p "$w/h" "$w/claude"
codex="$w/h/.codex"
agy="$w/h/.t3/userdata/providers/antigravity"

run() { env CODEX_HOME= T3CODE_HOME= HOME="$w/h" CLAUDE_DIR="$w/claude" "$@" bash "$tree/scripts/himmel-doctor.sh" --root "$tree" --only C143 --no-color 2>&1 | awk '/C143|himmel-doctor:/ { print; if ((getline nxt) > 0 && nxt ~ /→/) print nxt }'; }
snap() { { find "$w/h" -print | LC_ALL=C sort; ls -lRA "$w/h"; } 2>&1; }

echo "-- no store at all"
out="$(run)"
printf '%s\n' "$out"
case "$out" in *'OK   C143-agent-store-sizes'*'not present: Codex sessions'*) ;; *) fail "missing stores were not reported as not present" ;; esac

echo "-- stores under their limits"
mkdir -p "$codex/sessions" "$codex/archived_sessions" "$agy/home-a"
head -c 3145728 /dev/zero > "$codex/sessions/one"
head -c 1048576 /dev/zero > "$codex/archived_sessions/old"
head -c 2097152 /dev/zero > "$codex/state_5.sqlite"
head -c 1048576 /dev/zero > "$agy/home-a/f"
before="$(snap)"
out="$(run)"
printf '%s\n' "$out"
case "$out" in *'OK   C143-agent-store-sizes'*'Codex sessions 3.0M'*'Codex thread database 2.0M'*'Antigravity provider homes 1.0M'*) ;; *) fail "the sizes were not reported" ;; esac

echo "-- one store over its limit"
out="$(run HIMMEL_DOCTOR_CODEX_SESSIONS_MAX_MB=2)"
printf '%s\n' "$out"
case "$out" in *'WARN C143-agent-store-sizes: Codex sessions 3.0M is over its 2.0M limit'*) ;; *) fail "the store over its limit was not named" ;; esac
case "$out" in *'copy the history out first'*'retention job'*) ;; *) fail "the remedy does not point to the history copy and the retention job" ;; esac
after="$(snap)"

echo "-- listing before and after the checks"
if [ "$before" = "$after" ]; then echo "identical"; else fail "the check changed the disk"; fi

echo "-- 100,000 empty files and a spent time cap"
mkdir -p "$agy/home-a/many"
(cd "$agy/home-a/many" && seq 1 100000 | xargs touch)
out="$(run HIMMEL_DOCTOR_STORE_SCAN_BUDGET=0)"
case "$out" in *'INFO C143-agent-store-sizes'*'(partial)'*'scan time cap'*) ;; *) printf '%s\n' "$out"; fail "a capped scan was not reported as partial" ;; esac
echo "INFO, reported (partial), naming the scan time cap; how far the scan got differs from run to run"
echo 'EVIDENCE-CLAIM holds'
