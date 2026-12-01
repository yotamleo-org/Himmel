#!/usr/bin/env bash
set -uo pipefail
[ "$(uname -s)" = Linux ] || exit 0
HERE="$(cd "$(dirname "$0")" && pwd)" || exit 1
parent="${HIMMEL_TEST_TMPDIR:-${TMPDIR:-${HOME}/himmel_tmp}}"
mkdir -p "$parent" || exit 1
work="$(mktemp -d "$parent/chief-wait-t3-ctx.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
mkdir "$work/home" || exit 1
export HOME="$work/home" WORK="$work" HIMMEL_TEST_FIXTURE=1 HIMMEL_CONTEXT_DEFAULTS_ROOT="$work"
export CHIEF_WAIT_TICK="$work/tick" CHIEF_WAIT_USAGE="$work/bank"
export CHIEF_WAIT_T3_CTX="$work/ctx" CHIEF_WAIT_T3_CTX_TIMEOUT=1
export CHIEF_WAIT_T3_CTX_REPEAT_SEC=900
export CHIEF_WAIT_INTERVAL=1 CHIEF_WAIT_POLL_SEC=0.1
export CHIEF_WAIT_BUDGET="$work/no-op" WAIT_SWEEP_CMD="$work/no-op" WAIT_FOCUS_CMD="$work/no-op"
printf '#!/usr/bin/env bash\necho "TICK 00:00 capacity=ok"\n' > "$work/tick" || exit 1
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$work/bank" || exit 1
printf '#!/usr/bin/env bash\nexit 0\n' > "$work/no-op" || exit 1
cat > "$work/ctx" <<'EOF' || exit 1
#!/usr/bin/env bash
if [ "$HOME" != "$WORK/home" ]; then
    printf 'context probe inherited a non-fixture home\n' > "$WORK/bad-selector"
    exit 2
fi
expected=(--doc "$WORK/chief.md" --over-limit)
[ -z "${EXPECT_CONTEXT_MANIFEST:-}" ] || expected+=(--manifest "$EXPECT_CONTEXT_MANIFEST")
if [ "$#" -ne "${#expected[@]}" ]; then
    printf 'unexpected context selector: %s\n' "$*" > "$WORK/bad-selector"
    exit 2
fi
for arg in "${expected[@]}"; do
    if [ "$1" != "$arg" ]; then
        printf 'unexpected context selector: %s (wanted %s)\n' "$1" "$arg" > "$WORK/bad-selector"
        exit 2
    fi
    shift
done
[ ! -e "$WORK/slow" ] || exec sleep 3
[ ! -e "$WORK/broken" ] || exit 127
cat "$WORK/rows"
EOF
chmod +x "$work/tick" "$work/bank" "$work/no-op" "$work/ctx" || exit 1
mkdir "$work/consoles" || exit 1
inbox="$work/consoles/chief.md"
touch "$inbox" "$work/chief.md" || exit 1
printf '%s\n' '{"workers":[]}' > "$work/selected.fleet.json" || exit 1
printf 'HIMMEL-1\tt1\tp1\tcodex/model\tcodex_worker\t260000\t250000\t10\n' > "$work/rows" || exit 1
sample() {
    local rc=0
    EXPECT_CONTEXT_MANIFEST="$work/selected.fleet.json" CHIEF_WAIT_NOW="$1" \
        timeout -k 1 4 bash "$HERE/chief-wait.sh" "$inbox" --doc "$work/chief.md" \
        --workers-from "$work/selected.fleet.json" > "$work/out" || rc=$?  # gnu-ok: Linux-only chief waiter
    if [ -f "$work/bad-selector" ]; then
        cat "$work/bad-selector" >&2
        return 1
    fi
    if [[ "$rc" != 0 && "$rc" != 124 && "$rc" != 137 ]]; then
        cat "$work/out" >&2
        return "$rc"
    fi
}
assert_absent() {
    local rc=0
    grep "$1" "$2" || rc=$?
    [ "$rc" -eq 1 ]
}
sample 1000 || exit 1
grep -Fx 'WAKE t3-ctx HIMMEL-1 t1 pth=p1 model=codex/model role=codex_worker used=260000 limit=250000 reread=10' "$work/out" || exit 127
sample 1300 || exit 1
assert_absent '^WAKE t3-ctx' "$work/out" || exit 1
sample 1901 || exit 1
grep -q '^WAKE t3-ctx HIMMEL-1 t1 ' "$work/out" || exit 1
printf 'HIMMEL-1\tt1\tp2\tcodex/model\tcodex_worker\t260000\t250000\t10\n' > "$work/rows" || exit 1
sample 2802 || exit 1
assert_absent '^WAKE t3-ctx' "$work/out" || exit 1
touch "$work/slow" || exit 1
sample 2900 || exit 1
grep -Fx 'WAKE t3-ctx skipped=timeout timeout_s=1 rc=124' "$work/out" || exit 1
touch "$work/.context-defaults-off" || exit 1
sample 3900 || exit 1
assert_absent '^WAKE t3-ctx' "$work/out" || exit 1

printf '%s\n' '{"workers":[{"label":"N1","lockless":true,"lane":"t3","doc":"fixture.md"}]}' > "$work/chief.fleet.json" || exit 1
export BRIDGE_ROOT="$work/bridge" RELAY_BATCH_CENSUS="$work/no-op" RELAY_BATCH_T3_WAITING="$work/no-op"
export RELAY_BATCH_T3_CTX="$work/ctx" RELAY_BATCH_T3_CTX_TIMEOUT=1
export RELAY_BATCH_T3_BUDGET=55
relay() {
    EXPECT_CONTEXT_MANIFEST="" bash "$HERE/relay-batch.sh" "$work/chief.md" --successor fixture-chief > "$work/relay.out" || return "$?"
    if [ -f "$work/bad-selector" ]; then
        cat "$work/bad-selector" >&2
        return 1
    fi
}
relay || exit 1
assert_absent '^T3-CTX' "$work/relay.out" || exit 1
rm "$work/.context-defaults-off" || exit 1
relay || exit 1
grep -Fx 'T3-CTX-SKIPPED rc=124' "$work/relay.out" || exit 1
rm "$work/slow" || exit 1
relay || exit 1
grep -Fx $'T3-CTX HIMMEL-1\tt1\tp2\tcodex/model\tcodex_worker\t260000\t250000\t10' "$work/relay.out" || exit 1
touch "$work/broken" || exit 1
sample 4000 || exit 1
grep -Fx 'WAKE t3-ctx skipped=error timeout_s=1 rc=127' "$work/out" || exit 1
relay || exit 1
grep -Fx 'T3-CTX-SKIPPED rc=127' "$work/relay.out" || exit 1
RELAY_BATCH_T3_BUDGET=1 relay || exit 1
grep -Fx 'T3-CTX-SKIPPED rc=124' "$work/relay.out" || { cat "$work/relay.out"; exit 1; }
