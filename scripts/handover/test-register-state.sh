#!/usr/bin/env bash
# test-register-state.sh — register-state.sh, the single writer of
# registry.json. Hermetic: every path under a mktemp dir, registry via --registry.
set -euo pipefail

fail() { echo "FAIL: $1" >&2; exit 1; }
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/register-state.sh"
tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT
reg="$tmp/reg/registry.json"
state="$tmp/state"; mkdir -p "$state"
mkrepo() { mkdir -p "$tmp/$1"; git init -q "$tmp/$1"; }
mkrepo alpha; mkrepo beta; mkdir -p "$tmp/x"; mkrepo x/alpha

run() { set +e; out=$(bash "$script" "$@" 2>&1); rc=$?; set -e; }
nrepos() { node -e 'process.stdout.write(String(Object.keys(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).repos).length))' "$reg"; }

run --check --repo-path "$tmp/alpha" --registry "$reg"
[ "$rc" -eq 3 ] || fail "check on missing registry should be rc 3 (got $rc: $out)"

run --repo-path "$tmp/alpha" --state-host "$state" --user tester --registry "$reg" --init
[ "$rc" -eq 0 ] || fail "init+register rc=$rc: $out"
[ -f "$state/tester/counter.md" ] && [ -f "$state/tester/status.md" ] && [ -d "$state/tester/_templates" ] \
  || fail "init did not bootstrap the state dir"
[ "$(nrepos)" = "1" ] || fail "expected 1 entry"
run --check --repo-path "$tmp/alpha" --registry "$reg"
[ "$rc" -eq 0 ] || fail "check after register should be rc 0 (got $rc)"
echo "ok: init registers and bootstraps"

run --repo-path "$tmp/alpha" --state-host "$state" --user tester --registry "$reg" --init
[ "$rc" -eq 0 ] && [ "$(nrepos)" = "1" ] || fail "re-run must be an idempotent no-op (rc=$rc: $out)"
echo "ok: idempotent"

run --repo-path "$tmp/x/alpha" --state-host "$state" --user tester --registry "$reg" --name alpha
[ "$rc" -eq 2 ] || fail "name collision for a different path must be rc 2 (got $rc: $out)"
run --repo-path "$tmp/x/alpha" --state-host "$state" --user tester --registry "$reg" --name alpha-two
[ "$rc" -eq 2 ] || fail "bucket collision must be rc 2 (got $rc: $out)"
case "$out" in *bucket_name*) ;; *) fail "bucket collision message should name bucket_name: $out" ;; esac
[ "$(nrepos)" = "1" ] || fail "a refused write must leave the registry untouched"
echo "ok: collisions refused, registry untouched"

state2="$tmp/state2"; mkdir -p "$state2/tester"; echo "# x" > "$state2/tester/item.md"
run --repo-path "$tmp/beta" --state-host "$state2" --user tester --registry "$reg" --init
[ "$rc" -eq 2 ] || fail "--init over existing .md state must be refused (got $rc: $out)"
run --repo-path "$tmp/beta" --state-host "$state2" --user tester --registry "$reg" --init-if-empty
[ "$rc" -eq 0 ] && [ ! -e "$state2/tester/counter.md" ] || fail "--init-if-empty must register without bootstrapping non-empty state (rc=$rc: $out)"
echo "ok: --init refuses non-empty state; --init-if-empty registers it as-is"

run --repo-path "$tmp/beta" --state-host "$state2" --user '../evil' --registry "$tmp/reg2.json" --init
[ "$rc" -eq 1 ] && [ ! -e "$tmp/evil" ] || fail "a user slug with path separators must be rejected (rc=$rc: $out)"
echo "ok: user slug validated"

run --repo-path "$tmp/beta" --state-host "$state2" --user tester --registry "$tmp/reg3.json" --bucket-name '../evil'
[ "$rc" -eq 1 ] && [ ! -e "$tmp/reg3.json" ] || fail "a bucket name with path separators must be rejected (rc=$rc: $out)"
echo "ok: bucket name validated"

mkdir "$tmp/reg2.json.lock"
run --repo-path "$tmp/beta" --state-host "$state2" --user tester --registry "$tmp/reg2.json" --init-if-empty
[ "$rc" -eq 2 ] || fail "a held registry lock must refuse (rc=$rc: $out)"
rmdir "$tmp/reg2.json.lock"
run --repo-path "$tmp/beta" --state-host "$state2" --user tester --registry "$tmp/reg2.json" --init-if-empty
[ "$rc" -eq 0 ] && [ ! -e "$tmp/reg2.json.lock" ] || fail "lock must be released after a run (rc=$rc: $out)"
echo "ok: registry lock held -> refused, released after use"

race_reg="$tmp/race/registry.json"
mkdir -p "$race_reg.lock"
printf '%s\n' first > "$race_reg.lock/owner"
out=$(
    export RACE_REGISTRY_LOCK="$race_reg.lock"
    # The registration subprocess invokes these exported test shims.
    # shellcheck disable=SC2329
    mkdir() {
        if [ "$#" -eq 1 ] && [ "$1" = "$RACE_REGISTRY_LOCK" ]; then return 0; fi
        command mkdir "$@"
    }
    # shellcheck disable=SC2329
    sleep() { :; }
    export -f mkdir sleep
    bash "$script" --repo-path "$tmp/beta" --state-host "$state2" --user tester --registry "$race_reg"
) && rc=0 || rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$race_reg" ] && [ "$(cat "$race_reg.lock/owner")" = first ] \
    || fail "a false mkdir success must leave the registry and the original claim untouched (rc=$rc: $out)"
echo "ok: a registration that loses the owner claim leaves the registry alone"

root="$(cd "$here/../.." && pwd)"
cp_dir="$tmp/projcopy"; mkdir -p "$cp_dir/scripts/handover" "$cp_dir/scripts/lib" "$tmp/state3"
cp "$script" "$cp_dir/scripts/handover/"; cp "$root/scripts/lib/git-clean.sh" "$root/scripts/lib/user-slug.sh" "$cp_dir/scripts/lib/"
out=$(env -u CLAUDE_PLUGIN_ROOT HIMMEL_REPO="$root" bash "$cp_dir/scripts/handover/register-state.sh" --repo-path "$tmp/alpha" --state-host "$tmp/state3" --user tester --registry "$tmp/reg4.json" --init 2>&1) && rc=0 || rc=$?
[ "$rc" -eq 0 ] && [ -f "$tmp/state3/tester/_templates/standalone-brief.md" ] || fail "init_templates_from_himmel_repo: --init from a project copy must find templates under HIMMEL_REPO (rc=$rc: $out)"
echo "ok: init_templates_from_himmel_repo"

echo "PASS"
