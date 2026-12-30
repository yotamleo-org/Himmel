#!/usr/bin/env bash
# evidence: chief-census.sh lists a chief that only the session registry names, and leaves it unnamed when the start-time check fails.
# not-shown: a live chief and the station's process list; the process, its registry row and pgrep are stand-ins (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/telegram/chief-census.sh::claude_sessions --registry
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-census.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/proc/4242" "$w/cfg/sessions" || fail "cannot make the fixture"
printf '#!/usr/bin/env bash\necho 4242\n' > "$w/pgrep"
chmod +x "$w/pgrep"
printf '%s\0' claude --output-format stream-json > "$w/proc/4242/cmdline"
printf '{"pid":4242,"procStart":"777","entrypoint":"t3-code","name":"demo-chief"}' > "$w/cfg/sessions/4242.json"

census() {
    printf '4242 (claude) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 %s 20\n' "$1" > "$w/proc/4242/stat"
    CLAUDE_CONFIG_DIR="$w/cfg" CLAUDE_SESSIONS_PROC="$w/proc" CLAUDE_SESSIONS_PGREP="$w/pgrep" \
        bash scripts/telegram/chief-census.sh
}

unset SESSION_NAME_REGISTRY_FILE SESSION_NAME_PROC_STAT_FILE
echo 'a claude process with no -n flag; the registry names it demo-chief, procStart 777'
live="$(census 777)" || fail "the census failed"
echo "census row with start time 777: '$live'"
reused="$(census 888)" || fail "the census failed"
echo "census row with start time 888: '$reused'"
if [ "$live" = "$(printf '4242\tdemo-chief\t\t')" ] && [ "$reused" = "$(printf '4242\t\t\t')" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
fail "live='$live' reused='$reused'"
