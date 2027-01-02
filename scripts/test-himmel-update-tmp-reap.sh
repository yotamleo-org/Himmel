#!/usr/bin/env bash
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/himmel-update.sh"
[ -f "$SCRIPT" ] || { echo "FAIL: $SCRIPT not found" >&2; exit 1; }
src_scripts="$(dirname "$SCRIPT")"

# shellcheck source=lib/himmel-tmp.sh
. "$src_scripts/lib/himmel-tmp.sh"
TMP="$(himmel_tmp_mkdir test-himmel-update-tmp-reap)" || exit 1
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
export CLAUDE_CONFIG_DIR="$TMP/no-claude-config"
export HIMMELCTL_CACHE_DIR="$TMP/himmelctl-cache"
export HIMMEL_PROVENANCE_DIR="$HOME/.himmel"
mkdir -p "$HOME" "$HIMMELCTL_CACHE_DIR" || exit 1
unset HIMMEL_UPDATE_CHANNEL T3CODE_HOME HIMMEL_CONFIG_DIR HIMMEL_FLAGS_TSV

pass=0
fail=0
assert_pass() { pass=$((pass + 1)); echo "  PASS: $1"; }
assert_fail() { fail=$((fail + 1)); echo "  FAIL: $1"; }
has() { grep -q -- "$1" <<< "$2"; }
check_has() { if has "$2" "$3"; then assert_pass "$1"; else assert_fail "$1 — expected '$2', got: $3"; fi; }
check_eq() { if [ "$2" = "$3" ]; then assert_pass "$1"; else assert_fail "$1 — expected '$2', got '$3'"; fi; }

CLONE="$TMP/clone"
mkdir -p "$CLONE/scripts/guardrails" "$CLONE/scripts/lib" "$CLONE/scripts/luna" "$CLONE/scripts/lanes" "$CLONE/scripts/himmelctl/lib" || exit 1
if ! { cp "$SCRIPT" "$CLONE/scripts/himmel-update.sh" \
    && cp "$src_scripts/guardrails/lib.sh"        "$CLONE/scripts/guardrails/lib.sh" \
    && cp "$src_scripts/lib/cadence-format.sh"    "$CLONE/scripts/lib/cadence-format.sh" \
    && cp "$src_scripts/lib/load-dotenv.sh"       "$CLONE/scripts/lib/load-dotenv.sh" \
    && cp "$src_scripts/lib/resolve-bun.sh"       "$CLONE/scripts/lib/resolve-bun.sh" \
    && cp "$src_scripts/lib/claude-version.sh"    "$CLONE/scripts/lib/claude-version.sh" \
    && cp "$src_scripts/lib/update-channel.sh"    "$CLONE/scripts/lib/update-channel.sh" \
    && cp "$src_scripts/lib/plugin-cache-drift.sh"    "$CLONE/scripts/lib/plugin-cache-drift.sh" \
    && cp "$src_scripts/lib/subagent-caps.sh"     "$CLONE/scripts/lib/subagent-caps.sh" \
    && cp "$src_scripts/lib/himmel-tmp.sh"        "$CLONE/scripts/lib/himmel-tmp.sh" \
    && cp "$src_scripts/lib/flags.sh"             "$CLONE/scripts/lib/flags.sh" \
    && cp "$src_scripts/lib/flags.tsv"            "$CLONE/scripts/lib/flags.tsv" \
    && cp "$src_scripts/lib/prim.sh"              "$CLONE/scripts/lib/prim.sh" \
    && cp "$src_scripts/lib/crontab-locked-rmw.sh" "$CLONE/scripts/lib/crontab-locked-rmw.sh" \
    && cp "$src_scripts/lib/sha256-bin.sh"        "$CLONE/scripts/lib/sha256-bin.sh" \
    && cp "$src_scripts/lib/chokepoint-seam-guard.sh" "$CLONE/scripts/lib/chokepoint-seam-guard.sh" \
    && cp "$src_scripts/chokepoints.json"         "$CLONE/scripts/chokepoints.json" \
    && cp "$src_scripts/himmelctl/lib/bypass-flags.json" "$CLONE/scripts/himmelctl/lib/bypass-flags.json" \
    && cp "$src_scripts/lanes/plugin-profiles.json" "$CLONE/scripts/lanes/plugin-profiles.json" \
    && cp "$src_scripts/lanes/plugin-profiles.mjs" "$CLONE/scripts/lanes/plugin-profiles.mjs" \
    && cp "$src_scripts/lib/is-main.mjs"          "$CLONE/scripts/lib/is-main.mjs" \
    && git init --quiet "$CLONE"; }; then
    echo "FAIL: mock clone setup" >&2
    exit 1
fi

CSTATE="$TMP/cron-state"
mkdir -p "$CSTATE"
FAKE_CRONTAB="$TMP/crontab-fake.sh"
{
    printf '#!/bin/sh\nCSTATE="%s"\n' "$CSTATE"
    cat <<'FAKE'
case "${1:-}" in
    -l) [ -f "$CSTATE/crontab" ] || { echo "no crontab for fakeuser" >&2; exit 1; }; cat "$CSTATE/crontab" ;;
    -) cat > "$CSTATE/crontab" ;;
    *) exit 64 ;;
esac
FAKE
} > "$FAKE_CRONTAB"
chmod +x "$FAKE_CRONTAB"
export TMP_REAP_CADENCE_CRONTAB="$FAKE_CRONTAB"
export TMP_REAP_CADENCE_LOG="$HOME/.himmel/tmp-reap.log"

run() {
    RC=0
    OUT="$(cd "$CLONE" && bash scripts/himmel-update.sh "$@" 2>&1)" || RC=$?
}
rows() { local n; n="$(grep -c "# HIMMEL-TmpReap$" "$CSTATE/crontab" 2>/dev/null)"; echo "${n:-0}"; }

echo "--only tmp_reap: the cadence script missing from the checkout skips with one line"
run --only tmp_reap
check_eq  "exit 0" 0 "$RC"
check_has "names the missing script" "tmp-reap-cadence.sh is not in this checkout" "$OUT"
check_has "status row reads skipped" "tmp_reap *skipped" "$OUT"
check_eq  "no cron row" 0 "$(rows)"

cp "$src_scripts/luna/tmp-reap-cadence.sh" "$CLONE/scripts/luna/tmp-reap-cadence.sh"
cp "$src_scripts/tmp-reap.sh" "$CLONE/scripts/tmp-reap.sh"

echo "--only tmp_reap: a crontab write that is refused or gets no answer reads skipped"
printf '0 3 * * * echo keep-me\n' > "$CSTATE/crontab"
before="$(cksum < "$CSTATE/crontab")"
for kind in refused unanswered; do
    { printf '#!/bin/sh\n[ "$1" = -l ] && exec cat "%s"\n' "$CSTATE/crontab"
      if [ "$kind" = refused ]; then echo 'echo "crontab: Operation not permitted" >&2; exit 1'; else echo 'exec sleep 30'; fi
    } > "$TMP/crontab-$kind.sh"
    chmod +x "$TMP/crontab-$kind.sh"
    started=$SECONDS
    TMP_REAP_CADENCE_CRONTAB="$TMP/crontab-$kind.sh" CRONTAB_WRITE_TIMEOUT=2 run --only tmp_reap
    check_eq  "$kind: exit 0" 0 "$RC"
    check_has "$kind: status row reads skipped with the reason" "tmp_reap *skipped .*refused or got no answer; the next update tries again" "$OUT"
    check_eq  "$kind: crontab bytes unchanged" "$before" "$(cksum < "$CSTATE/crontab")"
    if [ $((SECONDS - started)) -lt 25 ]; then assert_pass "$kind: the update ends on its own"; else assert_fail "$kind: the update took $((SECONDS - started))s"; fi
done
rm -f "$CSTATE/crontab"

echo "--only tmp_reap: arms the hourly reaper row"
run --only tmp_reap
check_eq  "exit 0" 0 "$RC"
check_eq  "one HIMMEL-TmpReap row" 1 "$(rows)"
check_has "the row runs this checkout's reaper" "$CLONE/scripts/tmp-reap.sh --apply" "$(cat "$CSTATE/crontab")"
check_has "status row reads updated" "tmp_reap *updated" "$OUT"

echo "--only tmp_reap: a second run changes nothing and says so"
before="$(cksum < "$CSTATE/crontab")"
run --only tmp_reap
check_eq  "exit 0" 0 "$RC"
check_eq  "crontab bytes unchanged" "$before" "$(cksum < "$CSTATE/crontab")"
check_has "status row reads up-to-date" "tmp_reap *up-to-date" "$OUT"

echo "--only tmp_reap: a paused row is reported skipped and left alone"
printf '#2520# 17 * * * * bash tmp-reap.sh --apply # HIMMEL-TmpReap\n' > "$CSTATE/crontab"
before="$(cksum < "$CSTATE/crontab")"
run --only tmp_reap
check_eq  "exit 0" 0 "$RC"
check_eq  "crontab bytes unchanged" "$before" "$(cksum < "$CSTATE/crontab")"
check_has "status row reads skipped with the reason" "tmp_reap *skipped .*paused in the crontab, left alone; to switch it on again: disarm, then arm" "$OUT"
if has "tmp_reap *updated" "$OUT"; then assert_fail "status row never reads updated: $OUT"; else assert_pass "status row never reads updated"; fi

echo "--only tmp_reap: a linked worktree is not armed"
printf '\n' > "$CSTATE/crontab"
mv "$CLONE/.git" "$TMP/real-git" && printf 'gitdir: %s/elsewhere\n' "$TMP" > "$CLONE/.git"
run --only tmp_reap
check_has "says it is a linked worktree" "linked worktree" "$OUT"
check_has "status row reads skipped" "tmp_reap *skipped" "$OUT"
check_eq  "no cron row" 0 "$(rows)"
rm -f "$CLONE/.git"; mv "$TMP/real-git" "$CLONE/.git"

echo "--only tmp_reap: an unreadable crontab fails the step, never arms"
printf '#!/bin/sh\necho "crontab: denied" >&2\nexit 1\n' > "$TMP/crontab-denied.sh"
chmod +x "$TMP/crontab-denied.sh"
RC=0
OUT="$(cd "$CLONE" && TMP_REAP_CADENCE_CRONTAB="$TMP/crontab-denied.sh" bash scripts/himmel-update.sh --only tmp_reap 2>&1)" || RC=$?
check_eq  "exit 1" 1 "$RC"
check_has "status row reads failed" "tmp_reap *failed" "$OUT"

echo "usage and unknown-item texts name tmp_reap"
run --help
check_has "usage lists the item" "tmp_reap" "$OUT"
run --only no_such_item
check_eq  "unknown item exits 2" 2 "$RC"
check_has "unknown-item list names tmp_reap" "harness_links tmp_reap" "$OUT"

echo
echo "RESULTS: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || exit 1
exit 0
