#!/usr/bin/env bash
# evidence: stopping the validator during a Boat reap leaves the saved start record intact and the next reap succeeds.
# verify: fix
# mutate: scripts/vm/boat/boat-pool.sh::pool state unchanged::+1
# not-shown: a live Boat account or interruption of the whole process group. The pool uses local state and no remote machines (https://docs.boat.dev/cli-reference.md).
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
work="$(mktemp -d "${TMPDIR:?}/pool-state.XXXXXX")" || exit 2 # prim-ok: isolated recorder scratch
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/pool/default" || exit 2
cp scripts/vm/boat/fixtures/fake-boat-cli.sh "$work/bin/boat" || exit 2
file="$work/pool/default/pool.json"
echo '{"version": 1, "sandboxes": [], "starts": [1]}' >"$work/before"
cp "$work/before" "$file" || exit 2
cat >"$work/bin/jq" <<'SH'
#!/usr/bin/env bash
if [[ $1 == -ce && $2 == '.state | select('* ]]; then
    echo "stopping the validator" >&2
    kill -TERM "$$"
fi
PATH="${PATH#*:}" exec jq "$@"
SH
chmod +x "$work/bin/jq" || exit 2

reap() {
    env -i PATH="$PATH" HOME="$work" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$work/bin/boat" \
        HIMMEL_BOAT_STATE="$work" HIMMEL_BOAT_EVIDENCE="$work" HIMMEL_BOAT_POOL_STATE="$work/pool" \
        bash scripts/vm/boat/boat-pool.sh reap --pool default
}
PATH="$work/bin:$PATH" reap 2>"$work/err"
rc=$?
grep -qF 'stopping the validator' "$work/err" || exit 2
echo "Interrupted reap exited $rc. Saved bytes: $(wc -c <"$file")"
[ "$rc" = 2 ] || fail "update was accepted"
cmp -s "$work/before" "$file" || fail "saved state changed"
reap || fail "next reap failed"
jq -e '.starts == [1]' "$file" >/dev/null || fail "start record lost"
echo "The next reap kept the recorded start."
echo "EVIDENCE-CLAIM holds"
