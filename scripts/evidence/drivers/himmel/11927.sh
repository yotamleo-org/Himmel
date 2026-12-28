#!/usr/bin/env bash
# evidence: a merge block on a T3 worker's PR, whose brief has no resume_cwd, reaches the chief whose manifest lists a brief for the branch's ticket, not the newest chief.
# verify: fix
# mutate: scripts/lib/merge-block-alert.sh::[[ $lower =~ $key_re ]] && by_key="$f"
set -u
# not-shown: a real GitHub block, a real chief process or a brief written by a live relay-bind.sh run (https://github.com/yotamleo-org/Himmel)

repo="${EVIDENCE_REPO:-$PWD}"
setup() { echo "setup: $1"; exit 2; }
for tool in jq timeout; do command -v "$tool" >/dev/null 2>&1 || setup "$tool is needed"; done

tmp="$(mktemp -d "${TMPDIR:?}/ev11927.XXXXXX")" || setup "mktemp failed" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$tmp"' EXIT
b="$tmp/bridge/consoles"
mkdir -p "$b" "$tmp/handovers" "$tmp/proc" || setup "no fixture folders"

: >"$tmp/pids"
pid=40000
for chief in ownerchief newerchief; do
    pid=$((pid + 1))
    : >"$b/$chief.md"
    printf 'hb=%s pid=%s key=- tick=ok state=waiting\n' "$(date +%s)" "$$" >"$b/$chief.md.wait"
    mkdir -p "$tmp/proc/$pid" && printf 'claude\0-n\0%s\0' "$chief" >"$tmp/proc/$pid/cmdline"
    echo "$pid" >>"$tmp/pids"
done
touch -t 202001010000 "$b/ownerchief.md"

key=DEMO-11927
doc="$tmp/handovers/$key-N1-t3-d.md"
printf '# %s - a T3 thread bound to the chief - worker N1 (t3)\n\n> **Writes:** a.sh\n\n## Results\n' "$key" >"$doc"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1","lane":"t3"}]}\n' "$doc" >"$tmp/handovers/ownerchief.fleet.json"

# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n[ "${1:-}" = -x ] || exit 1\ncat "%s/pids"\n' "$tmp" >"$tmp/pgrep"
printf '#!/usr/bin/env bash\necho fix/demo-11927-route\n' >"$tmp/branch"
printf '#!/usr/bin/env bash\nexit 0\n' >"$tmp/sender"
chmod +x "$tmp/pgrep" "$tmp/branch" "$tmp/sender"

# shellcheck disable=SC2016
env -u HIMMEL_CONSOLE_NAME -u HIMMEL_CONSOLE_LEG HIMMEL_TEST_FIXTURE=1 \
    MERGE_BLOCK_ALERT_CMD="$tmp/sender" MERGE_BLOCK_ALERT_PR_BRANCH_CMD="$tmp/branch" \
    MERGE_BLOCK_ALERT_HANDOVER_DIR="$tmp/handovers" MERGE_BLOCK_ALERT_DIR="$tmp/sentinels" \
    MERGE_WATCH_ALERT_BRIDGE_ROOT="$tmp/bridge" CLAUDE_SESSIONS_PROC="$tmp/proc" CLAUDE_SESSIONS_PGREP="$tmp/pgrep" \
    bash -c '. "$0/scripts/lib/merge-block-alert.sh"; merge_block_alert octo/demo 42 aaaaaaaaaaaa rule' "$repo" 2>"$tmp/err" \
    || { echo "EVIDENCE-CLAIM fails: the alert call exited non-zero"; exit 1; }
grep 'route=' "$tmp/err"

got="$(grep -c MERGE-BLOCKED "$b/ownerchief.md") $(grep -c MERGE-BLOCKED "$b/newerchief.md")"
if [ "$got" = "1 0" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails: inbox lines owner and newer chief are $got, not 1 0"
exit 1
