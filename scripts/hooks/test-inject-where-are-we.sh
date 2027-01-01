#!/usr/bin/env bash
# Smoke test for scripts/hooks/inject-where-are-we.sh.
#
# Usage: bash scripts/hooks/test-inject-where-are-we.sh
# Hermetic: HIMMEL_REPO points at a throwaway root carrying only a COPY of
# scripts/where-are-we (so dock.mjs resolves) and deliberately NO .env (see
# HERMETIC_ROOT below), the STATE DIR is a temp override, and
# the refresh is a STUB — no real jira/gh/git network, no writes to the
# repo's own .where-are-we, and no leak of the operator's real .env into a
# gate case.
#
# Exit: 0 = all cases pass, 1 = at least one failed.
set -uo pipefail

unset WORKER_SESSION_LANE WORKER_SESSION_CONTEXT WORKER_SESSION_REPO WORKER_SESSION_EFFORT HEADED_ARM_LAUNCHER HEADED_ARM_LAUNCHER_ENV HEADED_ARM_RECORDER IMPL_GUARD_OK INLINE_IMPL_OK HIMMEL_CONSOLE_LEG HIMMEL_LEAN_WORKER_SESSION WORKER_SESSION_PROFILE WORKER_SESSION_PROFILE_SETTINGS WORKER_SESSION_PROFILE_PREFACE WORKER_SESSION_PROFILE_MCP_CONFIG CLAUDE_PROJECT_DIR 2>/dev/null || true

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

HOOK_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HOOK_DIR/inject-where-are-we.sh"
REPO_ROOT="$(cd "$HOOK_DIR/../.." && pwd)"
[ -x "$HOOK" ] || chmod +x "$HOOK" 2>/dev/null || true

FAILED=0
PASSED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

HERMETIC_ROOT="$TMP/hermetic-repo"
mkdir -p "$HERMETIC_ROOT/scripts"
cp -a "$REPO_ROOT/scripts/where-are-we" "$HERMETIC_ROOT/scripts/where-are-we"
mkdir -p "$HERMETIC_ROOT/scripts/lib"
cp "$REPO_ROOT/scripts/lib/is-main.mjs" "$HERMETIC_ROOT/scripts/lib/is-main.mjs"
[ -e "$HERMETIC_ROOT/.env" ] && { echo "FATAL: hermetic root unexpectedly has a .env" >&2; exit 1; }

seed_ledger() {
    local dir="$1"
    mkdir -p "$dir"
    printf '%s\n' '{"ts":"2026-01-01T00:00:00Z","source":"jira","key":"ACME-9","kind":"ticket","status":"in-progress"}' > "$dir/ledger.jsonl"
}

if [ "${1:-}" = "--selftest-hermetic" ]; then
    st="$TMP/selftest"; seed_ledger "$st"; touch "$st/.refreshed-at"
    HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$st" \
        WHERE_ARE_WE_BRANCH_OVERRIDE=main \
        HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" </dev/null 2>/dev/null
    exit $?
fi

echo "== suite hermeticity =="
leaked="$(HIMMEL_LEAN_WORKER_SESSION=1 bash "$0" --selftest-hermetic | sed -E 's#[^ ]*/selftest#SELFTEST_DIR#g')"; leaked_rc=$?
clean="$(bash "$0" --selftest-hermetic | sed -E 's#[^ ]*/selftest#SELFTEST_DIR#g')"; clean_rc=$?
if [ "$leaked_rc" -eq 0 ] && [ "$clean_rc" -eq 0 ] && [ "$leaked" = "$clean" ] && [ -n "$leaked" ]; then
    pass "suite is hermetic to a lean-worker caller"
else
    fail "suite is hermetic to a lean-worker caller (leaked_rc=$leaked_rc clean_rc=$clean_rc leaked='$leaked' clean='$clean')"
fi

state1="$TMP/s1"; seed_ledger "$state1"
out1="$(HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state1" \
    HIMMEL_WHERE_ARE_WE="" bash "$HOOK" </dev/null 2>/dev/null)"; rc1=$?
if [ "$rc1" = 0 ] && [ -z "$out1" ]; then
    pass "OFF -> empty output, exit 0"
else
    fail "OFF -> expected empty+0, got rc=$rc1 out='$out1'"
fi

state2="$TMP/s2"; seed_ledger "$state2"; touch "$state2/.refreshed-at"
out2="$(HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state2" \
    WHERE_ARE_WE_BRANCH_OVERRIDE=main \
    HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" </dev/null 2>/dev/null)"; rc2=$?
if [ "$rc2" = 0 ] \
    && grepq "$out2" -F '<system-reminder>' \
    && grepq "$out2" -F 'where-are-we ·' \
    && grepq "$out2" -F 'digest not loaded' \
    && [ -s "$state2/latest.md" ] \
    && grep -qF 'where-are-we ·' "$state2/latest.md"; then
    pass "digest route -> injects pointer + persists latest.md, exit 0"
else
    fail "digest route -> expected pointer+latest.md+0, got rc=$rc2 out='$out2'"
fi

state2b2="$TMP/s2big"; mkdir -p "$state2b2"
big2=$(head -c 90000 /dev/zero | tr '\0' 'x')
printf '{"ts":"2026-01-01T00:00:00Z","source":"jira","key":"ACME-9","kind":"ticket","status":"%s"}\n' "$big2" > "$state2b2/ledger.jsonl"
touch "$state2b2/.refreshed-at"
out2b2="$(HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state2b2" \
    WHERE_ARE_WE_BRANCH_OVERRIDE=main \
    HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" </dev/null 2>/dev/null)"; rc2b2=$?
if [ "$rc2b2" = 0 ] \
    && grepq "$out2b2" -F '<system-reminder>' \
    && grepq "$out2b2" -F 'digest not loaded' \
    && [ -s "$state2b2/latest.md" ]; then
    pass "large digest -> pointer still injected (no EPIPE silent exit), exit 0"
else
    fail "large digest -> expected pointer+latest.md+0, got rc=$rc2b2 out(head)='$(printf '%s' "$out2b2" | head -c 200)'"
fi

state2c="$TMP/s2card"; seed_ledger "$state2c"; touch "$state2c/.refreshed-at"
out2c="$(HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state2c" \
    WHERE_ARE_WE_BRANCH_OVERRIDE=feat/acme-9-card \
    HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" </dev/null 2>/dev/null)"; rc2card=$?
if [ "$rc2card" = 0 ] \
    && grepq "$out2c" -F '# ACME-9' \
    && grepq "$out2c" -F 'status:' \
    && ! grepq "$out2c" -F 'digest not loaded' \
    && [ ! -e "$state2c/latest.md" ]; then
    pass "card route -> injected inline, latest.md reserved (not written), exit 0"
else
    fail "card route -> expected inline card + no latest.md, got rc=$rc2card out='$out2c'"
fi

state2s="$TMP/s2share"; seed_ledger "$state2s"; touch "$state2s/.refreshed-at"
HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state2s" \
    WHERE_ARE_WE_BRANCH_OVERRIDE=main \
    HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" </dev/null >/dev/null 2>&1
HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state2s" \
    WHERE_ARE_WE_BRANCH_OVERRIDE=feat/acme-9-x \
    HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" </dev/null >/dev/null 2>&1
if [ -s "$state2s/latest.md" ] && grep -qxF '# Where are we' "$state2s/latest.md"; then
    pass "latest.md stays the digest after a later card render (reserved)"
else
    fail "latest.md was clobbered by the card render: $(cat "$state2s/latest.md" 2>/dev/null)"
fi

state2ca="$TMP/s2card_adv"; mkdir -p "$state2ca"
printf '%s\n' '{"ts":"2026-01-01T00:00:00Z","source":"jira","key":"ACME-9","kind":"ticket","status":"in-progress\n# Where are we\ndone"}' > "$state2ca/ledger.jsonl"
touch "$state2ca/.refreshed-at"
out2ca="$(HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state2ca" \
    WHERE_ARE_WE_BRANCH_OVERRIDE=feat/acme-9-card \
    HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" </dev/null 2>/dev/null)"; rc2ca=$?
if [ "$rc2ca" = 0 ] \
    && grepq "$out2ca" -F '# ACME-9' \
    && ! grepq "$out2ca" -F 'digest not loaded'; then
    pass "card w/ embedded heading -> still inline (not misclassified), exit 0"
else
    fail "card w/ embedded heading -> expected inline+0, got rc=$rc2ca out='$out2ca'"
fi

state2a="$TMP/s2a"; seed_ledger "$state2a"; touch "$state2a/.refreshed-at"
mkdir -p "$state2a/latest.md"
out2a="$(HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state2a" \
    WHERE_ARE_WE_BRANCH_OVERRIDE=main \
    HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" </dev/null 2>/dev/null)"; rc2a=$?
if [ "$rc2a" = 0 ] \
    && grepq "$out2a" -F '<system-reminder>' \
    && grepq "$out2a" -F 'where-are-we ·' \
    && ! grepq "$out2a" -F 'digest not loaded'; then
    pass "persist fails -> fail-open, full digest injected inline, exit 0"
else
    fail "persist fails -> expected full inline digest+0, got rc=$rc2a out='$out2a'"
fi

state2b="$TMP/s2b"; seed_ledger "$state2b"; touch "$state2b/.refreshed-at"
sentinel2b="$TMP/sentinel2b"
HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state2b" \
    HIMMEL_WHERE_ARE_WE=1 \
    HIMMEL_WHERE_ARE_WE_COLLECT_CMD="touch '$sentinel2b'" \
    bash "$HOOK" </dev/null >/dev/null 2>&1
sleep 1
if [ ! -e "$sentinel2b" ]; then
    pass "fresh marker -> no refresh spawned (debounced)"
else
    fail "fresh marker -> unexpected refresh spawn"
fi

out2c="$(HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state2" \
    HIMMEL_WHERE_ARE_WE=false bash "$HOOK" </dev/null 2>/dev/null)"; rc2c=$?
if [ "$rc2c" = 0 ] && [ -z "$out2c" ]; then
    pass "OFF via 'false' grammar -> empty output, exit 0"
else
    fail "OFF via 'false' -> expected empty+0, got rc=$rc2c out='$out2c'"
fi

state3="$TMP/s3"; seed_ledger "$state3"
sentinel="$TMP/sentinel3"
HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state3" \
    HIMMEL_WHERE_ARE_WE=1 \
    HIMMEL_WHERE_ARE_WE_COLLECT_CMD="sleep 3; touch '$sentinel' '$state3/.refreshed-at'" \
    bash "$HOOK" </dev/null >/dev/null 2>&1; rc3=$?
if [ "$rc3" = 0 ] && [ ! -e "$sentinel" ] && [ ! -e "$state3/.refreshed-at" ]; then
    pass "stale -> hook returned before refresh finished without claiming success"
else
    sv=no; [ -e "$sentinel" ] && sv=yes
    mv=no; [ -e "$state3/.refreshed-at" ] && mv=yes
    fail "stale -> expected non-blocking + no success marker, rc=$rc3 sentinel=$sv marker=$mv"
fi
sleep 4
if [ -e "$sentinel" ] && [ -e "$state3/.refreshed-at" ]; then
    pass "detached refresh finished and then marked success"
else
    fail "detached refresh never ran (no sentinel after wait)"
fi

for failure in failed interrupted; do
    failed_state="$TMP/$failure"; seed_ledger "$failed_state"
    failed_count="$failed_state/attempts"
    if [ "$failure" = failed ]; then failed_cmd="exit 1"; else failed_cmd='kill -TERM $$'; fi
    HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$failed_state" \
        HIMMEL_WHERE_ARE_WE=1 \
        HIMMEL_WHERE_ARE_WE_COLLECT_CMD="echo attempt >> '$failed_count'; $failed_cmd" \
        bash "$HOOK" </dev/null >/dev/null 2>&1
    sleep 1
    HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$failed_state" \
        HIMMEL_WHERE_ARE_WE=1 \
        HIMMEL_WHERE_ARE_WE_COLLECT_CMD="echo duplicate >> '$failed_count'" \
        bash "$HOOK" </dev/null >/dev/null 2>&1
    sleep 1
    if [ ! -e "$failed_state/.refreshed-at" ] && [ -f "$failed_count" ] \
        && [ "$(wc -l < "$failed_count" | tr -d ' ')" = 1 ]; then
        pass "$failure refresh -> remains stale and repeated session is debounced"
    else
        fail "$failure refresh -> false freshness or duplicate refresh"
    fi
done

race_shim="$TMP/race-shim"; mkdir -p "$race_shim"
real_node_for_race="$(command -v node)"
cat > "$race_shim/node" <<EOF
#!/bin/bash
if [ "\${1:-}" = "-e" ] && [[ "\${2:-}" == *statSync* ]]; then
  out="\$("$real_node_for_race" "\$@")"; rc=\$?; sleep 1; printf '%s' "\$out"; exit \$rc
fi
exec "$real_node_for_race" "\$@"
EOF
chmod +x "$race_shim/node"
race_state="$TMP/race"; seed_ledger "$race_state"
for racer in A B; do
    PATH="$race_shim:$PATH" HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$race_state" \
        HIMMEL_WHERE_ARE_WE=1 WHERE_ARE_WE_BRANCH_OVERRIDE=main \
        HIMMEL_WHERE_ARE_WE_COLLECT_CMD="echo $racer >> '$race_state/attempts'" \
        bash "$HOOK" </dev/null >/dev/null 2>&1 &
done
wait
sleep 1.5
race_n="$(wc -l < "$race_state/attempts" 2>/dev/null | tr -d ' ')"
if [ "${race_n:-0}" = 1 ]; then
    pass "two simultaneous stale startups -> exactly one collector start"
else
    fail "two simultaneous stale startups -> ${race_n:-0} collector starts (want 1)"
fi

age_dir() { node -e 'const fs=require("fs"); const t=Date.now()/1000-120; fs.utimesSync(process.argv[1], t, t)' "$1"; }

stale_state="$TMP/stale-claim"; seed_ledger "$stale_state"; mkdir "$stale_state/.refresh-started-at.claim"; age_dir "$stale_state/.refresh-started-at.claim"
HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$stale_state" HIMMEL_WHERE_ARE_WE=1 WHERE_ARE_WE_BRANCH_OVERRIDE=main \
    HIMMEL_WHERE_ARE_WE_COLLECT_CMD="echo S >> '$stale_state/attempts'" bash "$HOOK" </dev/null >/dev/null 2>&1
sleep 1
if [ "$(wc -l < "$stale_state/attempts" 2>/dev/null | tr -d ' ')" = 1 ] && [ ! -e "$stale_state/.refresh-started-at.claim" ]; then
    pass "a crashed holder's stale claim is taken over: one collector start, claim released"
else
    fail "stale claim takeover -> starts=$(wc -l < "$stale_state/attempts" 2>/dev/null | tr -d ' ') claim=$([ -e "$stale_state/.refresh-started-at.claim" ] && echo left || echo gone)"
fi

stale_race="$TMP/stale-race"; seed_ledger "$stale_race"; mkdir "$stale_race/.refresh-started-at.claim"; age_dir "$stale_race/.refresh-started-at.claim"
for racer in A B; do
    PATH="$race_shim:$PATH" HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$stale_race" \
        HIMMEL_WHERE_ARE_WE=1 WHERE_ARE_WE_BRANCH_OVERRIDE=main \
        HIMMEL_WHERE_ARE_WE_COLLECT_CMD="echo $racer >> '$stale_race/attempts'" \
        bash "$HOOK" </dev/null >/dev/null 2>&1 &
done
wait
sleep 1.5
stale_race_n="$(wc -l < "$stale_race/attempts" 2>/dev/null | tr -d ' ')"
if [ "${stale_race_n:-0}" = 1 ] && [ -z "$(find "$stale_race" -maxdepth 1 -name '.refresh-started-at.claim*' | head -n 1)" ]; then
    pass "two startups racing over a stale claim -> one collector start, no claim left behind"
else
    fail "stale-claim race -> ${stale_race_n:-0} collector starts, leftovers: $(find "$stale_race" -maxdepth 1 -name '.refresh-started-at.claim*' | tr '\n' ' ')"
fi

late_race="$TMP/late-race"; seed_ledger "$late_race"; mkdir "$late_race/.refresh-started-at.claim"; age_dir "$late_race/.refresh-started-at.claim"
: > "$late_race/.refresh-started-at"; age_dir "$late_race/.refresh-started-at"
late_shim="$TMP/late-shim"; mkdir -p "$late_shim"
cat > "$late_shim/order.cjs" <<'EOF'
const fs = require("fs"), me = process.env.RACER, stat = fs.statSync;
const mark = (name) => fs.writeFileSync(__dirname + "/" + name, "");
const wait = (name) => { for (let i = 0; i < 100 && !fs.existsSync(__dirname + "/" + name); i++) Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 100); };
let claims = 0;
fs.statSync = (path, ...rest) => {
    const seen = stat(path, ...rest);
    if (path.endsWith(".claim") && claims++ === 0) {
        if (me === "late") { mark("late-saw-old-claim"); wait("first-has-claim"); } else wait("late-saw-old-claim");
    }
    if (me === "first" && path.endsWith(".refresh-started-at")) { mark("first-has-claim"); wait("late-is-done"); }
    return seen;
};
if (me === "late") process.on("exit", () => mark("late-is-done"));
EOF
cat > "$late_shim/node" <<EOF
#!/bin/bash
if [ "\${1:-}" = "-e" ] && [[ "\${2:-}" == *'.claim'* ]]; then exec "$real_node_for_race" -r "$late_shim/order.cjs" "\$@"; fi
exec "$real_node_for_race" "\$@"
EOF
chmod +x "$late_shim/node"
for racer in first late; do
    PATH="$late_shim:$PATH" RACER="$racer" HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$late_race" \
        HIMMEL_WHERE_ARE_WE=1 WHERE_ARE_WE_BRANCH_OVERRIDE=main \
        HIMMEL_WHERE_ARE_WE_COLLECT_CMD="echo $racer >> '$late_race/attempts'" \
        bash "$HOOK" </dev/null >/dev/null 2>&1 &
done
wait
sleep 1.5
if [ -e "$late_shim/first-has-claim" ] && [ -e "$late_shim/late-is-done" ] && [ "$(cat "$late_race/attempts" 2>/dev/null)" = first ] \
    && [ -z "$(find "$late_race" -maxdepth 1 -name '.refresh-started-at.claim*' | head -n 1)" ]; then
    pass "a startup that saw the old claim does not take the new one: one collector start, no claim left behind"
else
    fail "late stale-claim takeover -> starts: $(tr '\n' ' ' < "$late_race/attempts" 2>/dev/null), steps: $(find "$late_shim" -maxdepth 1 -name '*-*' | tr '\n' ' ')"
fi

live_state="$TMP/live-claim"; seed_ledger "$live_state"; mkdir "$live_state/.refresh-started-at.claim"
HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$live_state" HIMMEL_WHERE_ARE_WE=1 WHERE_ARE_WE_BRANCH_OVERRIDE=main \
    HIMMEL_WHERE_ARE_WE_COLLECT_CMD="echo L >> '$live_state/attempts'" bash "$HOOK" </dev/null >/dev/null 2>&1
sleep 1
if [ ! -e "$live_state/attempts" ] && [ -d "$live_state/.refresh-started-at.claim" ]; then
    pass "a live claim held by another startup is left alone: no collector start"
else
    fail "live claim -> a startup went past a held claim or removed it"
fi

state4="$TMP/s4"; seed_ledger "$state4"
HIMMEL_REPO="$TMP/nonexistent-repo" WHERE_ARE_WE_STATE_DIR="$state4" \
    HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" </dev/null >/dev/null 2>&1; rc4=$?
if [ "$rc4" = 0 ]; then
    pass "broken root -> fail-open exit 0"
else
    fail "broken root -> expected exit 0, got rc=$rc4"
fi

state5="$TMP/s5"; seed_ledger "$state5"; touch "$state5/.refreshed-at"
out5="$(HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state5" \
    WHERE_ARE_WE_BRANCH_OVERRIDE=main HIMMEL_LEAN_WORKER_SESSION=1 \
    HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" </dev/null 2>/dev/null)"; rc5=$?
if [ "$rc5" = 0 ] && [ -z "$out5" ] && [ ! -e "$state5/latest.md" ]; then
    pass "lean worker -> no injection and no latest.md write, exit 0"
else
    fail "lean worker -> expected empty+no latest.md+0, got rc=$rc5 out='$out5'"
fi

state5b="$TMP/s5b"; seed_ledger "$state5b"; touch "$state5b/.refreshed-at"
out5b="$(HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state5b" \
    WHERE_ARE_WE_BRANCH_OVERRIDE=main HIMMEL_LEAN_WORKER_SESSION=0 \
    HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" </dev/null 2>/dev/null)"; rc5b=$?
if [ "$rc5b" = 0 ] && grepq "$out5b" -F 'digest not loaded'; then
    pass "HIMMEL_LEAN_WORKER_SESSION=0 -> today's pointer still injected (fail-open)"
else
    fail "lean guard is not fail-open: rc=$rc5b out='$out5b'"
fi

WT="$TMP/ticket-wt"; mkdir -p "$WT"
git -C "$WT" init -q 2>/dev/null
git -C "$WT" symbolic-ref HEAD refs/heads/feat/acme-9-wt
state6="$TMP/s6"; seed_ledger "$state6"; touch "$state6/.refreshed-at"
printf '{"hook_event_name":"SessionStart","cwd":"%s"}\n' "$WT" > "$TMP/payload6.json"
out6="$(HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state6" \
    HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" <"$TMP/payload6.json" 2>/dev/null)"; rc6=$?
if [ "$rc6" = 0 ] && grepq "$out6" -F '# ACME-9' && ! grepq "$out6" -F 'digest not loaded'; then
    pass "payload cwd on a ticket worktree -> that ticket's card (not the canonical checkout's digest)"
else
    fail "payload cwd branch ignored: rc=$rc6 out='$out6'"
fi
if command -v jq >/dev/null 2>&1; then
    WTQ="$TMP/ticket\"wt"; mkdir -p "$WTQ"
    git -C "$WTQ" init -q 2>/dev/null
    git -C "$WTQ" symbolic-ref HEAD refs/heads/feat/acme-9-wt
    state6q="$TMP/s6q"; seed_ledger "$state6q"; touch "$state6q/.refreshed-at"
    printf '{"hook_event_name":"SessionStart","cwd":"%s"}\n' "${WTQ//\"/\\\"}" > "$TMP/payload6q.json"
    out6q="$(HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state6q" \
        HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" <"$TMP/payload6q.json" 2>/dev/null)"; rc6q=$?
    if [ "$rc6q" = 0 ] && grepq "$out6q" -F '# ACME-9' && ! grepq "$out6q" -F 'digest not loaded'; then
        pass "payload cwd with an escaped quote is decoded -> that ticket's card"
    else
        fail "escaped-quote cwd not decoded: rc=$rc6q out='$out6q'"
    fi
fi
state6b="$TMP/s6b"; seed_ledger "$state6b"; touch "$state6b/.refreshed-at"
out6b="$(HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state6b" CLAUDE_PROJECT_DIR="$WT" \
    HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" </dev/null 2>/dev/null)"; rc6b=$?
if [ "$rc6b" = 0 ] && grepq "$out6b" -F '# ACME-9' && ! grepq "$out6b" -F 'digest not loaded'; then
    pass "CLAUDE_PROJECT_DIR on a ticket worktree -> that ticket's card"
else
    fail "CLAUDE_PROJECT_DIR branch ignored: rc=$rc6b out='$out6b'"
fi
state6c="$TMP/s6c"; seed_ledger "$state6c"; touch "$state6c/.refreshed-at"
out6c="$(HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state6c" \
    HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" </dev/null 2>/dev/null)"; rc6c=$?
if [ "$rc6c" = 0 ] && grepq "$out6c" -F 'digest not loaded'; then
    pass "no session dir at all -> falls back to HIMMEL_REPO (digest), exit 0"
else
    fail "no-session-dir fallback broke: rc=$rc6c out='$out6c'"
fi

echo "---"
echo "PASSED=$PASSED FAILED=$FAILED"
[ "$FAILED" = 0 ]
