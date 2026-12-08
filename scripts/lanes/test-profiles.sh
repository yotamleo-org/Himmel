#!/usr/bin/env bash
# selector: tree-scan
# Suite for profiles.sh: list, show, kind filters, JSON, ambiguity, the maintainer marker, and live checks that every derived launch line resolves.
# Scratch settings dir only; never touches ~/.himmel/launch-profiles.
# shellcheck disable=SC2015,SC2016  # ok() cannot fail; A && ok || bad is the intended guard
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
PROFILES="$HERE/profiles.sh"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_TEST_FIXTURE=1
export HIMMEL_PROFILE_SETTINGS_DIR="$TMP/launch-profiles"

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

LIST=$(bash "$PROFILES" list); rc=$?
[ "$rc" = 0 ] && ok "list exits 0" || bad "list rc=$rc"
for k in install launch agent route antigravity; do
    printf '%s\n' "$LIST" | grep "^$k " >/dev/null && ok "list covers kind $k" || bad "list has no $k row"
    ONLY=$(bash "$PROFILES" list --kind "$k");
    n_all=$(printf '%s\n' "$ONLY" | grep -c .)
    n_k=$(printf '%s\n' "$ONLY" | grep -c "^$k ")
    [ "$n_all" -gt 0 ] && [ "$n_all" = "$n_k" ] && ok "list --kind $k shows only $k" || bad "list --kind $k mixed or empty" "$n_all rows, $n_k of kind $k"
done

JSON=$(bash "$PROFILES" list --json)
printf '%s' "$JSON" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert {e["kind"] for e in d}=={"install","launch","agent","route","antigravity"}' \
    && ok "list --json is valid and covers five kinds" || bad "list --json invalid"

AMBIG=$(bash "$PROFILES" show auditor); rc=$?
[ "$rc" = 0 ] && ok "show auditor (ambiguous) exits 0" || bad "show auditor rc=$rc"
printf '%s\n' "$AMBIG" | grep '^== launch: auditor' >/dev/null && printf '%s\n' "$AMBIG" | grep '^== agent: auditor' >/dev/null \
    && ok "show auditor groups launch and agent" || bad "show auditor missing a kind"
printf '%s\n' "$AMBIG" | grep -F 'claude --agent auditor' >/dev/null && ok "agent launch line" || bad "agent launch line missing"

ONE=$(bash "$PROFILES" show auditor --kind launch)
printf '%s\n' "$ONE" | grep '^== launch: auditor' >/dev/null && ! printf '%s\n' "$ONE" | grep '^== agent:' >/dev/null \
    && ok "show auditor --kind launch narrows to launch" || bad "show --kind launch did not narrow"
bash "$PROFILES" show auditor --kind route >/dev/null 2>&1 && bad "auditor has no route entry named auditor" || ok "show auditor --kind route is an unknown pair (non-zero)"
bash "$PROFILES" show auditor --kind launch --json | python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert len(d)==1 and d[0]["kind"]=="launch"' \
    && ok "show --json narrows" || bad "show --json wrong"

MH=$(bash "$PROFILES" show maintainer-hooks --kind launch)
printf '%s\n' "$MH" | grep -F '<maintainer grant: no direct launch line' >/dev/null && ok "maintainer-hooks carries the non-relaunch marker" || bad "maintainer marker missing"
printf '%s\n' "$MH" | grep 'claude --settings' >/dev/null && bad "maintainer-hooks printed a relaunch command" || ok "maintainer-hooks prints no relaunch command"

bash "$PROFILES" show operator --kind launch | grep -F '<no settings overlay' >/dev/null && ok "operator (no overlay) prints no relaunch command" || bad "operator launch line"

bash "$PROFILES" show no-such-profile-zz >/dev/null 2>"$TMP/err"; rc=$?
[ "$rc" != 0 ] && [ -s "$TMP/err" ] && ok "unknown name exits non-zero with stderr" || bad "unknown name rc=$rc"
! bash "$PROFILES" frobnicate >/dev/null 2>&1 && ok "unknown subcommand is non-zero" || bad "unknown subcommand accepted"

ENTRIES=$(bash "$ROOT/scripts/docs/gen-profiles-catalog.sh" --entries-json)
lines_of() { printf '%s' "$ENTRIES" | python3 -I -c 'import json,sys; [print(e["name"]) for e in json.load(sys.stdin) if e["kind"]==sys.argv[1]]' "$1"; }

n=0
for name in $(lines_of launch); do
    n=$((n + 1))
    bash "$HERE/profile-settings.sh" "$name" >/dev/null 2>&1; rc=$?
    case "$name" in
        operator) [ "$rc" = 2 ] && ok "profile-settings.sh $name rc 2 (no settings overlay)" || bad "profile-settings.sh $name rc=$rc (want 2)" ;;
        maintainer-hooks) [ "$rc" = 4 ] && ok "profile-settings.sh $name rc 4" || bad "profile-settings.sh $name rc=$rc (want 4)" ;;
        *) [ "$rc" = 0 ] && ok "profile-settings.sh $name rc 0" || bad "profile-settings.sh $name rc=$rc" ;;
    esac
done
[ "$n" -gt 0 ] || bad "no launch profiles found"
bash "$HERE/profile-settings.sh" auditor --mcp-config >/dev/null 2>&1 && ok "profile-settings.sh auditor --mcp-config rc 0" || bad "--mcp-config failed for auditor"
[ ! -e "$HOME/.himmel/launch-profiles/.test-marker" ] && ok "live launch-profiles dir untouched by this suite (scratch dir used)" || bad "marker"

for name in $(lines_of route); do
    out=$(node "$HERE/route.mjs" ask --kind "$name" 2>&1); rc=$?
    if [ "$rc" = 0 ]; then ok "route.mjs ask --kind $name rc 0"
    else case "$out" in *'"refusal": "no-authority"'*) ok "route.mjs ask --kind $name resolves its row (needs an authority, rc $rc)" ;; *) bad "route.mjs ask --kind $name rc=$rc" ;; esac; fi
done
for name in $(lines_of install); do
    [ -f "$ROOT/docs/setup/profiles/$name.install-profile.json" ] && ok "install profile path exists: $name" || bad "install profile missing: $name"
done
[ -f "$ROOT/scripts/t3/antigravity-profiles.sh" ] && ok "antigravity-profiles.sh exists" || bad "antigravity-profiles.sh missing"
grep -q -- '--apply' "$ROOT/scripts/t3/antigravity-profiles.sh" && grep -q -- '--profile' "$ROOT/scripts/t3/antigravity-profiles.sh" \
    && ok "antigravity-profiles.sh accepts --apply and --profile" || bad "antigravity-profiles.sh flags unresolved"
for name in $(lines_of agent); do
    case "$(bash "$PROFILES" show "$name" --kind agent | grep '^launch line')" in *"claude --agent "*) ;; *) bad "agent $name launch line"; continue ;; esac
done
ok "every agent launch line is claude --agent"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
