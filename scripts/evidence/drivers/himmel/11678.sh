#!/usr/bin/env bash
# verify: feature
# evidence: fleet_runtime.py key-held exits 0 and names the holder when a worker doc of the key has a live owner record, also when --bucket is a relative or a symlinked path, and exits 1 once that owner is dead or when no worker doc holds the key.
# mutate: scripts/lib/fleet_runtime.py::root = Path(os.path.realpath(bucket))
set -u
# not-shown: the real chief fleet sidecar and the real worker spawn, replaced by a fixture sidecar and a sleeping child process read through procfs (https://en.wikipedia.org/wiki/Procfs).

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
show() { printf '%s\n' "${1//"$w"/scratch}" | sed -E 's|[^ ]*/[^ ]*|(path)|g'; }

[ -r /proc/self/stat ] || fail "needs procfs to read a live owner identity"
unset CDPATH
ROOT="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout to read"
w="$(mktemp -d "${TMPDIR:?}/ev-11678.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
w="$(cd "$w" && pwd)" || fail "no scratch directory"
export HOME="$w"
sleep 120 &
child=$!
trap 'kill "$child" 2>/dev/null; [ ! -L "$w.link" ] || rm -f "$w.link"; rm -rf "$w"' EXIT

key=TEST-7
doc="$w/$key-N1-worker.md"
printf '# worker\n' > "$doc"
python3 -I - "$ROOT" "$w" "$doc" "$child" <<'PY' || fail "could not write the fixture"
import importlib.util, json, sys
from pathlib import Path
repo, w, doc, pid = sys.argv[1:]
spec = importlib.util.spec_from_file_location('fr', repo + '/scripts/lib/fleet_runtime.py')
fr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fr)
anchor = Path(w) / 'fleet-control.json'
anchor.write_text(json.dumps({'family': 'fam', 'attempts': {'a1': {'attempt_id': 'a1', 'doc': doc, 'name': 'w1', 'owner': fr.identity(int(pid))}}}))
(Path(w) / 'chief.fleet.json').write_text(json.dumps({'workers': [{'doc': doc, 'label': 'w1'}], 'control': {'family': 'fam', 'anchor': str(anchor)}}))
PY

held() { python3 -I "$ROOT/scripts/lib/fleet_runtime.py" key-held "$1" --bucket "$w"; }

out="$(held "$key" 2>"$w/err")"
rc=$?
[ "$rc" = 0 ] || show "$out $(cat "$w/err")"
[ "$rc" = 0 ] || fail "a live owner did not hold the key (rc=$rc)"
case "$out" in *"\"pid\": $child"*) ;; *) fail "the holder line did not name the owner pid" ;; esac
echo "live owner: held"

ln -s "$w" "$w.link" || fail "could not link the bucket"
for bucket in "$w.link" "${w##*/}"; do
    out="$(cd "${w%/*}" && python3 -I "$ROOT/scripts/lib/fleet_runtime.py" key-held "$key" --bucket "$bucket" 2>"$w/err")"
    rc=$?
    [ "$rc" = 0 ] || show "$out $(cat "$w/err")"
    [ "$rc" = 0 ] || fail "a live owner did not hold the key through --bucket $(show "$bucket") (rc=$rc)"
    case "$out" in *"\"pid\": $child"*) ;; *) fail "the holder line did not name the owner pid through --bucket $(show "$bucket")" ;; esac
done
echo "linked and relative bucket: held"

held TEST-8 >/dev/null 2>&1
[ $? = 1 ] || fail "a key no worker doc names was reported held"
echo "other key: not held"

kill "$child"
wait "$child" 2>/dev/null
held "$key" >/dev/null 2>&1
[ $? = 1 ] || fail "a dead owner still held the key"
echo "dead owner: not held"
echo "EVIDENCE-CLAIM holds"
exit 0
