#!/usr/bin/env bash
# evidence: proc_uuid reads its uuid through the PROC_QUERY_UUID_FILE seam, so a failed read that left partial output is exercised without a /proc, and the partial text is never returned.
# not-shown: a real macOS host; PROC_QUERY_PORTABLE=1 stands in for a host with no /proc
# mutate: scripts/lib/proc-query.sh::if [ -n "${PROC_QUERY_UUID_FILE:-}" ] || proc_has_procfs; then u=$(cat "${PROC_QUERY_UUID_FILE:-/proc/sys/kernel/random/uuid}" 2>/dev/null) || u=""; fi # read-sink-ok: test seam; the text is only used as a uuid, never run or sent anywhere
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tree=$PWD
lib="$tree/scripts/lib/proc-query.sh"
[ -f "$lib" ] || fail "run this driver from the repository root"
work="$(mktemp -d "${TMPDIR:?}/ev-12828.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" || fail "cannot make the stub folder"
cat > "$work/bin/cat" <<STUB
#!/bin/sh
[ "\$1" = "$work/uuid" ] && { : > "$work/cat-called"; echo partial; exit 1; }
exec $(command -v cat) "\$@"
STUB
printf '#!/bin/sh\nexit 127\n' > "$work/bin/uuidgen"
chmod +x "$work/bin/cat" "$work/bin/uuidgen"

echo '$ PROC_QUERY_PORTABLE=1 PROC_QUERY_UUID_FILE=<f> proc_uuid   (cat <f> prints "partial", exits 1; uuidgen missing)'
rc=0
out="$(PROC_QUERY_PORTABLE=1 PROC_QUERY_UUID_FILE="$work/uuid" PATH="$work/bin:$PATH" bash -c '. "$1"; proc_uuid' _ "$lib")" || rc=$?
called=no
[ -e "$work/cat-called" ] && called=yes
echo "exit $rc, output '$out', failed read reached: $called"
bad=""
[ "$called" = yes ] || bad="$bad failed-read-branch-not-exercised"
[ "$rc" = 1 ] || bad="$bad exit=$rc"
[ -z "$out" ] || bad="$bad partial-leaked"
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
