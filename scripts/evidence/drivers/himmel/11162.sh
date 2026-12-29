#!/usr/bin/env bash
# evidence: doctor C100 reads the manifest of the newest live fleet attempt, not the first listed attempt whose manifest exists, and a python3 that errors is reported with its own error text, not a bare "python3 failed".
# verify: fix
# mutate: scripts/himmel-doctor.sh::records.reverse()
set -u
# not-shown: a real fleet runtime ack, since a stand-in at scripts/lib/fleet_runtime.py in a scratch copy of the tree prints a clean answer and records the --manifest it was asked about; the error comes from a python3 shim (https://docs.python.org/3/using/cmdline.html#cmdoption-I)

w="$(mktemp -d "${TMPDIR:?}/ev-11162.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
doctor=scripts/himmel-doctor.sh
[ -f "$doctor" ] || { echo "setup: himmel-doctor.sh is absent"; exit 2; }

mkdir -p "$w/root/u/r" "$w/shim"
old="$w/root/u/r/old.fleet.json"
new="$w/root/u/r/new.fleet.json"
printf '{}\n' > "$old"
printf '{}\n' > "$new"
printf '{"family":"f","attempts":{"a1":{"attempt_id":"a1","phase":"launched","began_ticks":900,"manifest":"%s"},"a2":{"attempt_id":"a2","phase":"launched","began_ticks":100,"manifest":"%s"}}}\n' "$old" "$new" > "$w/root/u/r/fleet-control.json"
printf '{"managed":true,"unknown":[],"legacy_unknown":[],"launched":[]}' > "$w/answer.json"
tree="$w/tree"
if ! mkdir -p "$tree" || ! cp -R scripts "$tree/"; then echo "setup: no scratch copy of the tree"; exit 2; fi
cat > "$tree/scripts/lib/fleet_runtime.py" <<'STUB'
import os
import sys

with open(os.environ["ACK_ARGS_OUT"], "w") as out:
    out.write(" ".join(sys.argv[1:]) + "\n")
with open(os.environ["ACK_JSON"]) as answer:
    sys.stdout.write(answer.read())
STUB
real_py="$(command -v python3)" || { echo "setup: no python3"; exit 2; }
cat > "$w/shim/python3" <<STUB
#!/usr/bin/env bash
case "\$*" in *" -c "*) echo "shim-python: boom from the answer reader" >&2; exit 3 ;; esac
exec "$real_py" "\$@"
STUB
chmod 755 "$w/shim/python3"

export HANDOVER_DIR="$w/root"
export ACK_ARGS_OUT="$w/args" ACK_JSON="$w/answer.json"
run() { bash "$tree/$doctor" --root "$tree" --no-color --only C100 2>&1; }
plain() { sed "s|[^ ]*/ev-11162\.[^ /]*|.|g"; }
bad=""

echo "== two attempts have manifests on disk; the older is listed first"
: > "$w/args"
run > "$w/out1"
asked="$(cat "$w/args")"
echo "   ack asked: ${asked##* }" | plain
case "$asked" in *"--manifest $new") ;; *) bad="$bad oldest-manifest-read" ;; esac

echo "== a python3 that errors"
out2="$(PATH="$w/shim:$PATH" run)"
printf '%s\n' "$out2" | grep 'C100' | head -n 2 | plain
case "$out2" in *"boom from the answer reader"*) ;; *) bad="$bad error-text-lost" ;; esac
if printf '%s\n' "$out2" | grep -q 'python3 failed$'; then bad="$bad bare-python3-failed"; fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
