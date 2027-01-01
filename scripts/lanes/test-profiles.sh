#!/usr/bin/env bash
# selector: tree-scan
# shellcheck disable=SC2015,SC2016
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
PROFILES="$HERE/profiles.sh"
GEN="$ROOT/scripts/docs/gen-profiles-catalog.sh"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/home" "$TMP/cwd" || exit 1
export HOME="$TMP/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$TMP/home/no-lane-policy.json"
export HIMMEL_TEST_FIXTURE=1
export HIMMEL_PROFILE_SETTINGS_DIR="$TMP/launch-profiles"
export HIMMEL_ROUTE_LEDGER="$TMP/ledger.jsonl"

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; if [ -n "${2:-}" ]; then printf '       %s\n' "$2"; fi; }

LIST=$(bash "$PROFILES" list); rc=$?
[ "$rc" = 0 ] && ok "list exits 0" || bad "list rc=$rc"
for k in install launch agent route antigravity; do
    printf '%s\n' "$LIST" | grep "^$k " >/dev/null && ok "list covers kind $k" || bad "list has no $k row"
    ONLY=$(bash "$PROFILES" list --kind "$k")
    n_all=$(printf '%s\n' "$ONLY" | grep -c .)
    n_k=$(printf '%s\n' "$ONLY" | grep -c "^$k ")
    [ "$n_all" -gt 0 ] && [ "$n_all" = "$n_k" ] && ok "list --kind $k shows only $k" || bad "list --kind $k mixed or empty" "$n_all rows, $n_k of kind $k"
done

JSON=$(bash "$PROFILES" list --json)
printf '%s' "$JSON" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert {e["kind"] for e in d}=={"install","launch","agent","route","antigravity"}' \
    && ok "list --json is valid and holds a row per kind" || bad "list --json invalid or missing a kind"

ENTRIES=$(bash "$GEN" --entries-json)
same=$(python3 -I -c 'import json,sys; print(json.loads(sys.argv[1]) == json.loads(sys.argv[2]))' "$JSON" "$ENTRIES")
[ "$same" = True ] && ok "list --json parsed equals gen-profiles-catalog.sh --entries-json parsed" || bad "list --json differs from --entries-json"

AMBIG=$(bash "$PROFILES" show auditor); rc=$?
[ "$rc" = 0 ] && ok "show auditor (ambiguous) exits 0" || bad "show auditor rc=$rc"
printf '%s\n' "$AMBIG" | grep '^== launch: auditor' >/dev/null && printf '%s\n' "$AMBIG" | grep '^== agent: auditor' >/dev/null \
    && ok "show auditor holds a launch block and an agent block" || bad "show auditor missing a kind"

ONE=$(bash "$PROFILES" show auditor --kind launch)
printf '%s\n' "$ONE" | grep '^== launch: auditor' >/dev/null && ! printf '%s\n' "$ONE" | grep '^== agent:' >/dev/null \
    && ok "show auditor --kind launch narrows to launch" || bad "show --kind launch did not narrow"
bash "$PROFILES" show auditor --kind route >/dev/null 2>&1 && bad "auditor has no route entry named auditor" || ok "show auditor --kind route is an unknown pair (non-zero)"
bash "$PROFILES" show auditor --kind launch --json | python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert len(d)==1 and d[0]["kind"]=="launch"' \
    && ok "show --json narrows" || bad "show --json wrong"

bash "$PROFILES" show no-such-profile-zz >/dev/null 2>"$TMP/err"; rc=$?
[ "$rc" != 0 ] && [ -s "$TMP/err" ] && ok "unknown name exits non-zero with stderr" || bad "unknown name rc=$rc"
bash "$PROFILES" frobnicate >/dev/null 2>&1; rc=$?
[ "$rc" != 0 ] && ok "unknown subcommand is non-zero" || bad "unknown subcommand accepted"

launch_eq() {
    local got
    got=$(bash "$PROFILES" show "$2" --kind "$1" --json | python3 -I -c 'import json,sys; print(json.load(sys.stdin)[0]["launch_line"])')
    [ -n "$3" ] && [ "$got" = "$3" ] && ok "launch line $1 $2" || bad "launch line $1 $2" "got:  $got | want: $3"
}
launch_eq agent auditor 'claude --agent auditor'
launch_eq agent comment-review 'claude --agent himmel-ops:comment-review'
launch_eq launch auditor 'claude --settings "$(bash scripts/lanes/profile-settings.sh auditor)" --mcp-config "$(bash scripts/lanes/profile-settings.sh auditor --mcp-config)" --strict-mcp-config'
launch_eq launch worker-impl 'claude --settings "$(bash scripts/lanes/profile-settings.sh worker-impl)" --mcp-config "$(bash scripts/lanes/profile-settings.sh worker-impl --mcp-config)" --strict-mcp-config'
launch_eq launch chief-relay 'claude --settings "$(bash scripts/lanes/profile-settings.sh chief-relay)" --mcp-config "$(bash scripts/lanes/profile-settings.sh chief-relay --mcp-config)" --strict-mcp-config'
launch_eq launch bare 'claude --settings "$(bash scripts/lanes/profile-settings.sh bare)"'
launch_eq launch operator '<no settings overlay: profile-settings.sh writes no file for it; start claude without --settings>'
launch_eq launch maintainer-hooks '<maintainer grant: no direct launch line; operator uses profile-settings.sh maintainer-hooks --allow-maintainer outside Claude or provider-instances.sh --maintainer-hooks>'
launch_eq install operator 'himmelctl install --from-profile docs/setup/profiles/operator.install-profile.json'
launch_eq route audit 'node scripts/lanes/route.mjs ask --kind audit'
launch_eq antigravity design 'bash scripts/t3/antigravity-profiles.sh --apply --profile design'

MH=$(bash "$PROFILES" show maintainer-hooks --kind launch)
printf '%s\n' "$MH" | grep 'claude --settings' >/dev/null && bad "maintainer-hooks printed a relaunch command" || ok "maintainer-hooks prints no relaunch command"

lines_of() { printf '%s' "$ENTRIES" | python3 -I -c 'import json,sys; [print(e["name"]) for e in json.load(sys.stdin) if e["kind"]==sys.argv[1]]' "$1"; }

n=0
for name in $(lines_of launch); do
    n=$((n + 1))
    bash "$HERE/profile-settings.sh" "$name" >/dev/null 2>&1; rc=$?
    case "$name" in
        operator) [ "$rc" = 2 ] && ok "profile-settings.sh $name rc 2 (no settings overlay)" || bad "profile-settings.sh $name rc=$rc (want 2)" ;;
        maintainer-hooks) [ "$rc" = 4 ] && ok "profile-settings.sh $name rc 4 (maintainer grant)" || bad "profile-settings.sh $name rc=$rc (want 4)" ;;
        *) [ "$rc" = 0 ] && ok "profile-settings.sh $name rc 0" || bad "profile-settings.sh $name rc=$rc (want 0)" ;;
    esac
done
[ "$n" -gt 0 ] || bad "no launch profiles found"
bash "$HERE/profile-settings.sh" auditor --mcp-config >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "profile-settings.sh auditor --mcp-config rc 0" || bad "profile-settings.sh auditor --mcp-config rc=$rc"
bash "$HERE/profile-settings.sh" chief-relay --mcp-config >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "profile-settings.sh chief-relay --mcp-config rc 0 (empty server list)" || bad "profile-settings.sh chief-relay --mcp-config rc=$rc"

n=0
for name in $(lines_of route); do
    n=$((n + 1))
    out=$(node "$HERE/route.mjs" ask --kind "$name" --no-lanes 2>&1); rc=$?
    if [ "$name" = hard-call ]; then
        [ "$rc" = 0 ] && grep -qF '"rule": "H9"' <<<"$out" && grep -qF '"alias": "fable"' <<<"$out" && ok "hard-call picks Fable on H9" || bad "hard-call rc=$rc (want H9 Fable)"
    else
        [ "$rc" = 0 ] && ok "route.mjs ask --kind $name rc 0" || bad "route.mjs ask --kind $name rc=$rc (want 0)"
    fi
done
[ "$n" -gt 0 ] || bad "no route kinds found"

n=0
for name in $(lines_of install); do
    n=$((n + 1))
    (cd "$TMP/cwd" && HIMMEL_USER_SCOPE_INSTALL=1 node "$ROOT/scripts/himmelctl/bin.js" install --from-profile "$ROOT/docs/setup/profiles/$name.install-profile.json" --dry-run >/dev/null 2>&1); rc=$?
    [ "$rc" = 0 ] && ok "himmelctl install --from-profile $name --dry-run rc 0" || bad "himmelctl install --from-profile $name --dry-run rc=$rc"
done
[ "$n" -gt 0 ] || bad "no install profiles found"

AGY="$ROOT/scripts/t3/antigravity-profiles.sh"
AGY_LIST=$(bash "$AGY" --list 2>/dev/null); rc=$?
[ "$rc" = 0 ] && ok "antigravity-profiles.sh --list rc 0" || bad "antigravity-profiles.sh --list rc=$rc"
n=0
for name in $(lines_of antigravity); do
    n=$((n + 1))
    grep -qx "$name" <<<"$AGY_LIST" && ok "antigravity --list names $name" || bad "antigravity --list does not name $name"
    bash "$AGY" --dry-run --profile "$name" >/dev/null 2>&1; rc=$?
    [ "$rc" = 0 ] && ok "antigravity-profiles.sh --dry-run --profile $name rc 0" || bad "antigravity-profiles.sh --dry-run --profile $name rc=$rc"
done
[ "$n" -gt 0 ] || bad "no antigravity profiles found"

for name in $(lines_of agent); do
    want=$(bash "$PROFILES" show "$name" --kind agent --json | python3 -I -c '
import json, sys
e = json.load(sys.stdin)[0]
p = e["source"].split("/")
print("claude --agent " + (p[2] + ":" if p[0] == "marketplace" else "") + e["name"])')
    launch_eq agent "$name" "$want"
done

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
