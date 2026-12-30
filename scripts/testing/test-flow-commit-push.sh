#!/usr/bin/env bash
# Promise: a pull request that breaks one of the four commit and push checks goes red, whatever files it changes.
# Tests: scripts/hooks/check-commit-msg.sh scripts/hooks/check-push-target.sh scripts/hooks/check-platforms-tested.sh scripts/hooks/check-security-reviewed.sh
# Deterministic: a made-up home and file-transport origin per row, stand-ins for the network tools, no clock, no fixed wait; reads the committed HEAD.
# shellcheck disable=SC2015  # ok and no never fail, so A && ok || no is a safe if/else here
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=testlib-made-up-home.sh
# shellcheck disable=SC1091
. "$HERE/testlib-made-up-home.sh"
muh_need git
muh_need pre-commit

STAND_INS=(gh curl wget npm npx ssh)
TRAILERS_BOTH="Platforms tested: linux
Security reviewed: manual - flow suite row"
pass=0; fail=0
MUH_ROOT=""
ok() { echo "  PASS  $1"; pass=$((pass+1)); }
no() { echo "  FAIL  $1"; fail=$((fail+1)); }
die() { echo "FAIL: flow-commit-push could not set up: $1" >&2; exit 1; }

entry_of() {
    awk -v want="scripts/hooks/$1.sh" '
        function flush() { if (hit) printf "%s", buf; buf = ""; hit = 0; on = 0 }
        /^      - id: / { flush(); on = 1 }
        /^  - / { flush() }
        on && !/^[[:space:]]*#/ { buf = buf $0 "\n"; if ($1 == "entry:" && index($0, want)) hit = 1 }
        END { flush() }'
}

committed="$(git -C "$MUH_SRC" show HEAD:scripts/hooks/fixtures/former-commit-checks.yaml)" || die "no .pre-commit-config.yaml in HEAD"
settings="$(awk '/^[^ \t#-]/ { keep = !/^repos:/ } keep && !/^[[:space:]]*#/' <<<"$committed")"
config="$settings
repos:
  - repo: local
    hooks:"
for hook in check-commit-msg check-push-target check-platforms-tested check-security-reviewed; do
    block="$(entry_of "$hook" <<<"$committed")"
    [ -n "$block" ] || die "no entry in .pre-commit-config.yaml calls $hook.sh"
    config="$config
$block"
done

new_row() {
    local tool
    [ -z "${MUH_ROOT:-}" ] || rm -rf "$MUH_ROOT"
    muh_new "$1"
    for tool in "${STAND_INS[@]}"; do muh_stub "$tool" 1 || die "stand-in $tool"; done
    muh_repo scripts/hooks scripts/lib scripts/guardrails || die "the fixture repository"
    muh_fenced || die "the made-up home is not fenced"
    printf '%s\n' "$config" >"$MUH_ROOT/pre-commit-config.yaml"
    (cd "$MUH_REPO" && muh_run pre-commit install -c "$MUH_ROOT/pre-commit-config.yaml" --hook-type commit-msg --hook-type pre-push >/dev/null) || die "pre-commit install"
    seed="$(muh_run git -C "$MUH_REPO" rev-parse HEAD)"
    muh_run git -C "$MUH_REPO" checkout -q -b "feat/$1" || die "branch feat/$1"
    printf 'echo %s\n' "$1" >"$MUH_REPO/scripts/probe-$1.sh"
    muh_run git -C "$MUH_REPO" add "scripts/probe-$1.sh" || die "add"
}
commit() { rc=0; out="$(cd "$MUH_REPO" && muh_run git commit -m "$1" 2>&1)" || rc=$?; head="$(muh_run git -C "$MUH_REPO" rev-parse HEAD)"; }
push() { rc=0; out="$(cd "$MUH_REPO" && muh_run git push origin "$1" 2>&1)" || rc=$?; }
remote_ref() { muh_run git -C "$MUH_ORIGIN" rev-parse --verify --quiet "refs/heads/$1"; }
end_row() {
    local said
    said="$( { muh_fenced && muh_no_calls "${STAND_INS[@]}"; } 2>&1)" || no "$1 left the made-up home or called a stand-in: $said"
}

new_row r1
commit "test: [#1] row r1
$TRAILERS_BOTH"
push feat/r1
[ "$rc" -eq 0 ] && [ "$head" != "$seed" ] && [ "$(remote_ref feat/r1)" = "$head" ] \
    && ok "R1 a commit with both trailers is pushed" || no "R1 a good commit and push did not arrive (rc=$rc): $out"
end_row R1

new_row r2
commit "row r2 [#1] without a type"
if [ "$head" != "$seed" ]; then no "R2 the bad commit was made: $out"
elif [ "$rc" -ne 0 ] && grep -qF 'message does not match conventional commit format' <<<"$out"; then ok "R2 a bad subject is refused at commit"
else no "R2 refused for another reason (rc=$rc): $out"; fi
end_row R2

new_row r3
commit "test: [#1] row r3
$TRAILERS_BOTH"
[ "$head" != "$seed" ] || die "R3 commit: $out"
push HEAD:main
if [ "$(remote_ref main)" != "$seed" ]; then no "R3 the push to main moved origin/main: $out"
elif [ "$rc" -ne 0 ] && grep -qF "Direct push to 'main' is not allowed" <<<"$out"; then ok "R3 a push to main is refused"
else no "R3 refused for another reason (rc=$rc): $out"; fi
end_row R3

new_row r4
commit "test: [#1] row r4
Security reviewed: manual - flow suite row"
[ "$head" != "$seed" ] || die "R4 commit: $out"
push feat/r4
if remote_ref feat/r4 >/dev/null; then no "R4 the push without Platforms tested moved the remote ref: $out"
elif [ "$rc" -ne 0 ] && grep -qF 'platforms-check: this push touches' <<<"$out"; then ok "R4 a push without Platforms tested is refused"
else no "R4 refused for another reason (rc=$rc): $out"; fi
end_row R4

new_row r5
commit "test: [#1] row r5
Platforms tested: linux"
[ "$head" != "$seed" ] || die "R5 commit: $out"
push feat/r5
if remote_ref feat/r5 >/dev/null; then no "R5 the push without Security reviewed moved the remote ref: $out"
elif [ "$rc" -ne 0 ] && grep -qF 'security-review: this push touches non-docs code' <<<"$out"; then ok "R5 a push without Security reviewed is refused"
else no "R5 refused for another reason (rc=$rc): $out"; fi
end_row R5

echo "flow-commit-push: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
