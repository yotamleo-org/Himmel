#!/usr/bin/env bash
# evidence: inside a systemd unit (INVOCATION_ID set) the state observer finishes its ingest drain before it exits and leaves no ingest process behind, while outside a unit it still drains detached.
# not-shown: a real systemd unit and its KillMode=control-group kill, which the INVOCATION_ID variable stands in for
# not-shown: the real ingest transaction; a stub that sleeps and records its pid stands in for it
set -u

src="$PWD/scripts/state/observe.sh"
[ -f "$src" ] || { echo "setup: $src is absent"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12684.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/tree/scripts/state" "$w/home" "$w/db/spool"
cp "$src" "$w/tree/scripts/state/observe.sh"
cli_name=himmel
cat >"$w/tree/scripts/state/$cli_name-state.mjs" <<'JS'
import fs from 'node:fs';
const w = process.env.OBS_FG_W;
fs.writeFileSync(`${w}/ingest.pid`, String(process.pid));
await new Promise((r) => setTimeout(r, 1500));
for (const f of fs.readdirSync(`${w}/db/spool`)) if (f.endsWith('.obs')) fs.rmSync(`${w}/db/spool/${f}`, { recursive: true, force: true });
fs.writeFileSync(`${w}/ingest.done`, '1');
JS
chmod 700 "$w/db" "$w/db/spool"
printf '1 1\n' >"$w/db/active"
chmod 600 "$w/db/active"

observe() {
    rm -f "$w/ingest.pid" "$w/ingest.done"
    local mono
    mono="$(cut -d' ' -f1 /proc/uptime)"
    env -u INVOCATION_ID ${1:+INVOCATION_ID="$1"} HOME="$w/home" HIMMEL_TMP_ROOT="$(dirname "$w")" HIMMEL_STATE_DB_DIR="$w/db" \
        OBS_FG_W="$w" GH_REPO=o/n \
        bash "$w/tree/scripts/state/observe.sh" --repo-dir "$w" --read-ok 1 --limit 200 --tick-elapsed 1 --mono0 "$mono" </dev/null >/dev/null 2>&1
}
drained() { [ -e "$w/ingest.done" ] && echo yes || echo no; }
child() { [ -s "$w/ingest.pid" ] && kill -0 "$(cat "$w/ingest.pid")" 2>/dev/null && echo yes || echo no; }

bad=""
echo "== 1. observe.sh inside a unit (INVOCATION_ID set)"
observe test
sleep 0.5
u_done="$(drained)"
u_child="$(child)"
echo "   drain finished when observe.sh exited: $u_done"
echo "   ingest process still running: $u_child"
[ "$u_done" = yes ] || bad="$bad drain-unfinished-in-unit"
[ "$u_child" = no ] || bad="$bad child-survives-in-unit"

echo
echo "== 2. observe.sh outside a unit (INVOCATION_ID unset)"
observe ""
o_done="$(drained)"
echo "   drain finished when observe.sh exited: $o_done"
n=0
until [ -e "$w/ingest.done" ] || [ "$n" -ge 100 ]; do
    sleep 0.1
    n=$((n + 1))
done
o_late="$(drained)"
echo "   detached drain finished afterwards: $o_late"
[ "$o_done" = no ] || bad="$bad detached-became-foreground"
[ "$o_late" = yes ] || bad="$bad detached-drain-lost"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
