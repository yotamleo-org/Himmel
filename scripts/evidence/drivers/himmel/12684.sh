#!/usr/bin/env bash
# evidence: inside a systemd unit (INVOCATION_ID set) the state observer, run the way tick.sh runs it under a 2 s group timeout, hands its ingest drain to its own transient user unit and the drain still finishes, while outside a unit it still drains detached with no unit.
# not-shown: a real systemd unit, its KillMode=control-group teardown and a real user manager; a recording stand-in for the unit launcher takes their place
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
fs.writeFileSync(`${w}/ingest.done`, '1');
JS
cat >"$w/shim/systemd-run" <<'SH'
#!/bin/sh
w="$(dirname "$(dirname "$0")")"
printf '%s\n' "$*" | cut -c1-120 >"$w/unit.call"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --*) shift ;;
        *) break ;;
    esac
done
b="$1"; c="$2"; s="$(printf '%s' "$3" | sed 's/\$\$/$/g; s/%%/%/g')"
shift 3
setsid "$b" "$c" "$s" "$@" &
exit 0
SH
chmod 700 "$w/db" "$w/db/spool" "$w/shim/systemd-run"
printf '1 1\n' >"$w/db/active"
chmod 600 "$w/db/active"

tick_shaped_observe() {
    rm -f "$w/unit.call" "$w/ingest.done"
    local mono
    mono="$(cut -d' ' -f1 /proc/uptime)"
    # shellcheck disable=SC2016
    env -u INVOCATION_ID ${1:+INVOCATION_ID="$1"} PATH="$w/shim:$PATH" HOME="$w/home" HIMMEL_TMP_ROOT="$(dirname "$w")" HIMMEL_STATE_DB_DIR="$w/db" GH_REPO=o/n \
        timeout -k 1 2 bash -c 'exec bash "$1/scripts/state/observe.sh" --repo-dir "$2" --read-ok 1 --limit 200 --tick-elapsed 1 --mono0 "$3"' _ "$w/tree" "$w" "$mono" </dev/null >/dev/null 2>&1
}
wait_done() {
    local n=0
    until [ -e "$w/ingest.done" ] || [ "$n" -ge 150 ]; do
        sleep 0.1
        n=$((n + 1))
    done
    [ -e "$w/ingest.done" ] && echo yes || echo no
}
launched() { [ -s "$w/unit.call" ] && echo yes || echo no; }
user_unit() { grep -Eq '(^| )--user( |$)' "$w/unit.call" 2>/dev/null && grep -Eq '(^| )--collect( |$)' "$w/unit.call" 2>/dev/null && echo yes || echo no; }

bad=""
echo "== 1. tick-shaped observe.sh inside a unit (INVOCATION_ID set)"
tick_shaped_observe test
u_rc=$?
u_unit="$(user_unit)"
u_done="$(wait_done)"
echo "   drain handed to a transient user unit: $u_unit"
echo "   drain finished after the 2 s timeout: $u_done"
[ "$u_rc" -eq 0 ] || bad="$bad observer-timed-out-in-unit"
[ "$u_unit" = yes ] || bad="$bad no-transient-unit"
[ "$u_done" = yes ] || bad="$bad drain-unfinished-in-unit"

echo
echo "== 2. tick-shaped observe.sh outside a unit (INVOCATION_ID unset)"
tick_shaped_observe ""
o_rc=$?
o_unit="$(launched)"
o_done="$(wait_done)"
echo "   drain handed to a transient user unit: $o_unit"
echo "   detached drain finished afterwards: $o_done"
[ "$o_rc" -eq 0 ] || bad="$bad observer-timed-out-outside-a-unit"
[ "$o_unit" = no ] || bad="$bad unit-used-outside-a-unit"
[ "$o_done" = yes ] || bad="$bad detached-drain-lost"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
