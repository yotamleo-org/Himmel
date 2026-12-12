#!/usr/bin/env bash
# evidence: when the oneshot unit that runs the state observer finishes and its leftover processes are killed, the ingest drain the observer started survives and completes, and outside a unit the drain still runs detached.
# not-shown: a real systemd unit and its KillMode=control-group teardown and a real user manager; an environment marker on every process the oneshot spawns plays the cgroup, and a stand-in launcher plays the transient unit by starting its command detached with only the --setenv variables, without systemd's own unit setup
# not-shown: the real ingest transaction; a stub that sleeps stands in for it
set -u

src="$PWD/scripts/state/observe.sh"
[ -f "$src" ] || { echo "setup: $src is absent"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12684.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/tree/scripts/state" "$w/home" "$w/db/spool" "$w/shim"
cp "$src" "$w/tree/scripts/state/observe.sh"
cli_name=himmel
cat >"$w/tree/scripts/state/$cli_name-state.mjs" <<'JS'
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const w = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
await new Promise((r) => setTimeout(r, 3500));
for (const f of fs.readdirSync(`${w}/db/spool`)) if (f.endsWith('.obs')) fs.rmSync(`${w}/db/spool/${f}`, { recursive: true, force: true });
fs.writeFileSync(`${w}/ingest.done`, process.env.JIRA_PROJECT_KEY ?? '');
JS
cat >"$w/shim/systemd-run" <<'SH'
#!/bin/bash
senv=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        --setenv=*=*) senv+=("${1#--setenv=}") ;;
        --setenv=*)
            n="${1#--setenv=}"
            if printenv "$n" >/dev/null; then senv+=("$n=$(printenv "$n")"); fi
            ;;
        --*) ;;
        *) break ;;
    esac
    shift
done
args=()
for a in "$@"; do
    args+=("$(printf '%s' "$a" | sed 's/[$][$]/$/g')")
done
env -i "${senv[@]}" setsid "${args[@]}" &
exit 0
SH
cat >"$w/tick.sh" <<'TICK'
#!/bin/bash
exec timeout -k 1 2 bash -c 'exec bash "$1/scripts/state/observe.sh" --repo-dir "$2" --read-ok 1 --limit 200 --tick-elapsed 1 --mono0 "$3"' _ "$1" "$2" "$3"
TICK
chmod 700 "$w/db" "$w/db/spool" "$w/shim/systemd-run"
printf '1 1\n' >"$w/db/active"
chmod 600 "$w/db/active"

tick_shaped_observe() {
    rm -f "$w/ingest.done"
    local mono
    mono="$(cut -d' ' -f1 /proc/uptime)"
    env -u INVOCATION_ID ${1:+INVOCATION_ID="$1"} ${2:+ONESHOT_ID="$2"} PATH="$w/shim:$PATH" HOME="$w/home" HIMMEL_TMP_ROOT="$(dirname "$w")" HIMMEL_STATE_DB_DIR="$w/db" GH_REPO=o/n JIRA_PROJECT_KEY=HIM \
        bash "$w/tick.sh" "$w/tree" "$w" "$mono" </dev/null >/dev/null 2>&1
}
teardown() {
    local p
    for _ in 1 2 3; do
        for p in /proc/[0-9]*; do
            if grep -qz "^ONESHOT_ID=$1\$" "$p/environ" 2>/dev/null; then
                kill -TERM "${p#/proc/}" 2>/dev/null
            fi
        done
        sleep 0.2
    done
}
wait_done() {
    local n=0
    until [ -e "$w/ingest.done" ] || [ "$n" -ge 100 ]; do
        sleep 0.1
        n=$((n + 1))
    done
    [ -e "$w/ingest.done" ] && echo yes || echo no
}

bad=""
echo "== 1. the oneshot unit runs observe.sh the way tick.sh does, finishes, and its leftover processes are killed"
tick_shaped_observe test "oneshot-$$"
u_rc=$?
teardown "oneshot-$$"
echo "   observe.sh returned before the 2 s timeout: $([ "$u_rc" -eq 0 ] && echo yes || echo no)"
u_done="$(wait_done)"
echo "   ingest drain completed after the teardown: $u_done"
u_key="$(cat "$w/ingest.done" 2>/dev/null)"
echo "   the drain's ingest still saw JIRA_PROJECT_KEY: $([ "$u_key" = HIM ] && echo yes || echo no)"
[ "$u_rc" -eq 0 ] || bad="$bad observer-timed-out-in-unit"
[ "$u_done" = yes ] || bad="$bad drain-killed-by-teardown"
[ "$u_key" = HIM ] || bad="$bad jira-variable-dropped"

echo
echo "== 2. observe.sh outside a unit (INVOCATION_ID unset)"
tick_shaped_observe ""
o_rc=$?
echo "   observe.sh returned before the 2 s timeout: $([ "$o_rc" -eq 0 ] && echo yes || echo no)"
o_done="$(wait_done)"
echo "   detached drain completed afterwards: $o_done"
[ "$o_rc" -eq 0 ] || bad="$bad observer-timed-out-outside-a-unit"
[ "$o_done" = yes ] || bad="$bad detached-drain-lost"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
