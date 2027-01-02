#!/usr/bin/env bash
# test-tick-wakerstate.sh — tick.sh reports wakerstate=<label>:<state>[,...] for a held fleet
# worker whose waker ended, and leaves the field out otherwise.
# PLATFORM GUARD: The chief kit is Linux-only.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/tick.sh"
W="$(. "$HERE/../../lib/himmel-tmp.sh" && himmel_tmp_mkdir tick-wakerstate-test)" || exit 1
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$W"' EXIT
fails=0
check() {
    if [ "$2" = "$3" ]; then printf 'ok - %s\n' "$1"; else printf "FAIL - %s (want '%s' got '%s')\n" "$1" "$2" "$3"; fails=$((fails + 1)); fi
}

mkdir -p "$W/repo/scripts/handover" "$W/repo/scripts/lib" "$W/repo/scripts/lanes/lib" "$W/handover/inbox/.cursor" "$W/bin" "$W/proc" "$W/home" "$W/projects/p" "$W/chief-work/chain"

cat > "$W/repo/scripts/handover/queue-lock.sh" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  heartbeat) exit 0 ;;
  status) case "$2" in *-N810-*|*-N811-*|*-N812-*) printf '%s\n' 'status: FRESH'; exit 11 ;; *) printf '%s\n' free; exit 0 ;; esac ;;
esac
exit 2
STUB
printf '#!/usr/bin/env bash\nprintf "%%s\\n" 28\n' > "$W/repo/scripts/context-fill.sh"
cat > "$W/bin/date" <<'STUB'
#!/usr/bin/env bash
case "$1" in +%H:%M) printf '%s\n' 12:34 ;; *) /bin/date "$@" ;; esac
STUB
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/bin/pgrep"
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/bin/atq"
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/bin/gh"
# shellcheck disable=SC2016  # expands in the stub
printf '#!/usr/bin/env bash\ncat "$PS_FIXTURE"\n' > "$W/bin/ps"
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/bin/bun"
printf '%s\n' '    1     0 40-00:00:01 /sbin/init' > "$W/ps-none.txt"
cp "$HERE/../../lanes/ceiling-conformance.sh" "$W/repo/scripts/lanes/ceiling-conformance.sh"
cp "$HERE/../../lanes/lib/claude-sessions.sh" "$W/repo/scripts/lanes/lib/claude-sessions.sh"
cat > "$W/repo/scripts/lib/usage-preflight.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' 'bank-preflight: FLEET native=1 claudex=0 openrouter=0 reserved=0 total=1/8' >&2
printf '%s\n' PROCEED
STUB
chmod +x "$W/repo/scripts/handover/queue-lock.sh" "$W/repo/scripts/context-fill.sh" "$W/repo/scripts/lanes/ceiling-conformance.sh" "$W/repo/scripts/lib/usage-preflight.sh" "$W/bin/"*
printf '%s\n' '{"five_hour":{"utilization":30},"seven_day":{"utilization":28}}' > "$W/bank.json"

export PATH="$W/bin:$PATH"
export HOME="$W/home"
export HIMMEL_VMLEASE_PROBE="$W/no-vmlease-probe"
export HANDOVER_DIR="$W/handover" REPO="$W/repo" TICK_TMPDIR="$W" PS_FIXTURE="$W/ps-none.txt"
export TICK_BANK_CACHE_FILE="$W/bank.json" TICK_STATE_DIR="$W/state" CLAUDE_SESSIONS_PROC="$W/proc" TICK_FLEET_CENSUS_TTL=0
export TICK_LAUNCH_DIR="$W/chief-work" TICK_PROJECTS_DIR="$W/projects"
export DOC="$W/handover/chief.md" TOKEN=t WORKERS=''
export TICK_BUS_WAKER_DIR="$W/wstate"

mkleg() {
    local f="$W/handover/ACME-9$1.md"
    printf '# worker\n' > "$f"
    printf '%s' "$f"
}
state() { bash "$SUT" --workers "$1" 2>/dev/null | tr ' ' '\n' | sed -n 's/^wakerstate=//p' | head -n 1; }

held="$(mkleg 810-N810-held)"
held2="$(mkleg 811-N811-other)"
free="$(mkleg 801-N801-free)"
mkdir -p "$W/wstate"
check 'no waker state file: wakerstate is absent' '' "$(state "$held")"

printf 'rc4\n' > "$W/wstate/ACME-9810-N810-held"
check 'a held worker whose waker ended rc4 reads wakerstate=<label>:rc4' 'N810:rc4' "$(state "$held")"

printf 'rc3\n' > "$W/wstate/ACME-9811-N811-other"
check 'several workers list rc3 and rc4 side by side' 'N810:rc4,N811:rc3' "$(state "$held,$held2")"

printf 'capped\n' > "$W/wstate/ACME-9811-N811-other"
check 'a waker stopped at its rewake cap reads wakerstate=<label>:capped' 'N810:rc4,N811:capped' "$(state "$held,$held2")"

printf 'rc3\n' > "$W/wstate/ACME-9801-N801-free"
check 'a free worker is never wakerstate-flagged' '' "$(state "$free")"

printf 'junk\n' > "$W/wstate/ACME-9810-N810-held"
check 'an unknown state value is not reported' '' "$(state "$held")"

dated="$(mkleg 812-N812-dated-2026-10-20)"
printf 'junk\n' > "$W/wstate/ACME-9812-N812-dated-2026-10-20"
printf 'rc4\n' > "$W/wstate/ACME-9812-N812-dated"
check 'an unknown state under the first name does not hide a later name rc4' 'N812:rc4' "$(state "$dated")"

rm -rf "$W/wstate"
check 'no waker state dir: wakerstate is absent' '' "$(state "$held")"

if [ "$fails" -eq 0 ]; then echo 'all passed'; else echo "$fails failed"; exit 1; fi
