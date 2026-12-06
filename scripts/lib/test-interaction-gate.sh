#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is the check idiom
# scripts/lib/test-interaction-gate.sh - suite for interaction-gate.sh: interaction_target (the one
# scope test), the committed INTERACTION_GATE phase constant, and interaction_gate's pass, shadow,
# enforce, GO-bound, no-base and moving-tip behaviour against a stub helper and a local origin.
#
# Platform guard: POSIX bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
LIBF="$HERE/interaction-gate.sh"
# shellcheck source=./himmel-tmp.sh
# shellcheck disable=SC1091
. "$HERE/himmel-tmp.sh"
TOP="$(himmel_tmp_mkdir ci-igate)" || { echo "FAIL: himmel_tmp_mkdir"; exit 1; }
trap 'rm -rf "$TOP"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@e GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@e
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

if [ ! -r "$LIBF" ]; then echo "FAIL - interaction-gate.sh is missing"; echo "FAIL: 1 case(s) failed"; exit 1; fi

ORIGIN="$TOP/origin.git"; SEED="$TOP/seed"; ANCHOR="$TOP/anchor"
git init -q --bare -b main "$ORIGIN"
git init -q -b main "$SEED"
git -C "$SEED" commit -q --allow-empty -m one
git -C "$SEED" remote add origin "$ORIGIN"
git -C "$SEED" push -q origin main
git clone -q "$ORIGIN" "$ANCHOR"
git -C "$ANCHOR" remote set-url origin https://github.com/acme/widgets.git
git -C "$ANCHOR" config "url.$ORIGIN.insteadOf" https://github.com/acme/widgets.git
mkdir -p "$ANCHOR/scripts/handover/chief-kit"
export HIMMEL_INTERACTION_ANCHOR="$ANCHOR"
# shellcheck source=./interaction-gate.sh
# shellcheck disable=SC1091
. "$LIBF"

check "the committed phase is shadow" "$INTERACTION_GATE" shadow
for case_ in "acme/widgets 12 main" "Acme/Widgets 12 main"; do
  # shellcheck disable=SC2086
  interaction_target $case_; check "target true: $case_" "$?" 0
done
for case_ in "other/repo 12 main" "acme/widgets 12 release" "acme/widgets br-feature main" "acme/widgets 12a main" "acme/widgets 0 main" "acme/widgets '' main" "bad nwo 12 main"; do
  eval "interaction_target $case_"; rc=$?
  [ "$rc" -ne 0 ] && echo "ok - target false: $case_" || { echo "FAIL - target true for: $case_"; fails=$((fails+1)); }
done
interaction_gate other/repo 12 "$(printf 'a%.0s' $(seq 40))" main; check "a non-target is a no-op pass" "$?:$INTERACTION_AUDIT" "0:"

tip() { git -C "$ORIGIN" rev-parse refs/heads/main; }
STUB="$ANCHOR/scripts/handover/chief-kit/current-base-interaction.sh"
cat > "$STUB" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_ARGS"
n=$(wc -l < "$STUB_ARGS" | tr -d ' ')
if [ -n "${STUB_ADVANCE:-}" ] && [ "$n" -le "$STUB_ADVANCE" ]; then
  old=$(git -C "$STUB_ORIGIN" rev-parse refs/heads/main)
  new=$(git -C "$STUB_ORIGIN" commit-tree "$(git -C "$STUB_ORIGIN" rev-parse "$old^{tree}")" -p "$old" -m adv)
  git -C "$STUB_ORIGIN" update-ref refs/heads/main "$new"
  printf 'INTERACTION base=%s class=DISJOINT proof=-\n' "$old"; exit 0
fi
case "${STUB_MODE:-ok}" in
  ok) printf 'INTERACTION base=%s class=DISJOINT proof=-\n' "$(git -C "$STUB_ORIGIN" rev-parse refs/heads/main)"; exit 0 ;;
  refuse) printf 'INTERACTION-REFUSED reason=interaction\nNEXT: bash prove 12 abc\n'; exit 1 ;;
esac
STUBEOF
export STUB_ARGS="$TOP/args" STUB_ORIGIN="$ORIGIN"
H40=$(printf 'b%.0s' $(seq 40))
B40=$(printf 'c%.0s' $(seq 40))

: > "$STUB_ARGS"; STUB_MODE=ok interaction_gate acme/widgets 12 "$H40" main
check "full form passes and audits ok" "$?:${INTERACTION_AUDIT%% proof*}" "0:INTERACTION ok class=DISJOINT live=$(tip)"
check "full form passes no --b0" "$(grep -c -- '--b0' "$STUB_ARGS")" 0

: > "$STUB_ARGS"; STUB_MODE=ok interaction_gate acme/widgets 12 "$H40" main "$B40" none
check "GO-bound form passes --b0 and --proof" "$(cat "$STUB_ARGS")" "status 12 $H40 --b0 $B40 --proof none"
case "$INTERACTION_AUDIT" in "INTERACTION carry base=$B40 live=$(tip) "*) echo "ok - GO-bound audit is carry" ;; *) echo "FAIL - audit: $INTERACTION_AUDIT"; fails=$((fails+1)) ;; esac

STUB_MODE=refuse interaction_gate acme/widgets 12 "$H40" main
check "shadow never refuses, it audits" "$?:$INTERACTION_AUDIT:$INTERACTION_REASON" "0:INTERACTION shadow reason=interaction:interaction"
check "the refusal carries the prove command" "$INTERACTION_NEXT" "bash prove 12 abc"
INTERACTION_GATE=enforce
STUB_MODE=refuse interaction_gate acme/widgets 12 "$H40" main
check "enforce refuses with exit 30" "$?:$INTERACTION_AUDIT" "30:INTERACTION refused reason=interaction"

: > "$STUB_ARGS"; STUB_MODE=ok interaction_gate acme/widgets 12 "$H40" main --go-no-base
check "enforce refuses a GO with no base=" "$?:$INTERACTION_REASON" "30:no-base"
INTERACTION_GATE=shadow
: > "$STUB_ARGS"; STUB_MODE=ok interaction_gate acme/widgets 12 "$H40" main --go-no-base
check "shadow continues in the full form on a GO with no base=" "$?:$(grep -c -- '--b0' "$STUB_ARGS")" "0:0"

: > "$STUB_ARGS"; STUB_ADVANCE=1 STUB_MODE=ok interaction_gate acme/widgets 12 "$H40" main
check "one tip move is reclassified and passes" "$?:$(wc -l < "$STUB_ARGS" | tr -d ' ')" "0:2"
INTERACTION_GATE=enforce
: > "$STUB_ARGS"; STUB_ADVANCE=2 STUB_MODE=ok interaction_gate acme/widgets 12 "$H40" main
check "two tip moves refuse main-moving" "$?:$INTERACTION_REASON" "30:main-moving"
INTERACTION_GATE=shadow

echo
[ "$fails" -eq 0 ] && { echo "OK: all cases passed"; exit 0; }
echo "FAIL: $fails case(s) failed"; exit 1
