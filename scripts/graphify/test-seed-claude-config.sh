#!/usr/bin/env bash
# Hermetic tests for seed-claude-config.sh.
set -u
export HIMMEL_BILLED_OK=1

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER="$HERE/seed-claude-config.sh"
FAILS=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS + 1)); }

WS="$(mktemp -d -t graphify-seed-config.XXXXXX)" || exit 1
export HIMMEL_ROUTE_LEDGER="$WS/route-ledger.jsonl"
trap 'rm -rf "$WS"' EXIT

setup_home() {
  TEST_HOME="$1"
  mkdir -p "$TEST_HOME/.claude/plugins/marketplaces/himmel" "$TEST_HOME/.claude/hooks"
  printf 'subscription-auth-v1\n' > "$TEST_HOME/.claude/.credentials.json"
  cat > "$TEST_HOME/.claude/settings.json" <<'JSON'
{
  "model": "operator-default",
  "cleanupPeriodDays": 365,
  "hooks": {"SessionEnd": [{"hooks": [{"type": "command", "command": "should-not-run"}]}]},
  "disableAllHooks": false,
  "env": {
    "ANTHROPIC_BASE_URL": "https://wrong.invalid",
    "Claude_Code_Use_Bedrock": "1",
    "CLAUDE_CODE_OAUTH_TOKEN": "wrong-billing-path",
    "KEEP_ME": "yes"
  },
  "enabledPlugins": {
    "unknown-fixture@tests": true
  }
}
JSON
  printf '{}\n' > "$TEST_HOME/.claude/plugins/installed_plugins.json"
  printf '{}\n' > "$TEST_HOME/.claude/plugins/known_marketplaces.json"
  printf 'marketplace fixture\n' > "$TEST_HOME/.claude/plugins/marketplaces/himmel/source.txt"
}

run_seed() {
  HOME="$TEST_HOME" GRAPHIFY_CLAUDE_CONFIG_DIR="$TEST_HOME/.claude-graphify" bash "$HELPER"
}

SAME_DIR_HOME="$WS/same-dir-home"
setup_home "$SAME_DIR_HOME"
printf 'must survive\n' > "$SAME_DIR_HOME/.claude/hooks/SessionEnd"
same_dir_seed_rc=0
HOME="$SAME_DIR_HOME" \
GRAPHIFY_CLAUDE_CONFIG_DIR="$SAME_DIR_HOME/.claude/../.claude/" \
bash "$HELPER" > "$WS/same-dir-seed.log" 2>&1 || same_dir_seed_rc=$?
if [ "$same_dir_seed_rc" -ne 0 ] \
   && grep -q 'resolve to the same directory' "$WS/same-dir-seed.log"; then
  pass "resolved source/config directory collision fails clearly"
else
  fail "source/config directory collision did not fail clearly (rc=$same_dir_seed_rc)"
fi
if [ -d "$SAME_DIR_HOME/.claude/hooks" ] \
   && grep -qx 'must survive' "$SAME_DIR_HOME/.claude/hooks/SessionEnd"; then
  pass "rejected same-directory seed preserves the source hooks tree"
else
  fail "same-directory guard ran after mutating the source hooks tree"
fi

PARENT_DIR_HOME="$WS/parent-dir-home"
setup_home "$PARENT_DIR_HOME"
printf 'must survive parent guard\n' > "$PARENT_DIR_HOME/.claude/hooks/SessionEnd"
parent_dir_seed_rc=0
HOME="$PARENT_DIR_HOME" \
GRAPHIFY_CLAUDE_CONFIG_DIR="$PARENT_DIR_HOME" \
bash "$HELPER" > "$WS/parent-dir-seed.log" 2>&1 || parent_dir_seed_rc=$?
if [ "$parent_dir_seed_rc" -eq 4 ] \
   && grep -q 'resolved config directory.*contains resolved source directory' "$WS/parent-dir-seed.log"; then
  pass "config directory containing the source is rejected clearly"
else
  fail "config/source ancestor collision did not fail clearly (rc=$parent_dir_seed_rc)"
fi
if [ -d "$PARENT_DIR_HOME/.claude/hooks" ] \
   && grep -qx 'must survive parent guard' "$PARENT_DIR_HOME/.claude/hooks/SessionEnd"; then
  pass "rejected parent-directory seed preserves the source hooks tree"
else
  fail "parent-directory guard ran after mutating the source hooks tree"
fi

TEST_HOME="$WS/home"
setup_home "$TEST_HOME"
mkdir -p "$TEST_HOME/.claude-graphify/hooks"
printf 'stale hook\n' > "$TEST_HOME/.claude-graphify/hooks/SessionEnd"

if run_seed; then
  pass "first run seeds the graphify-dedicated Claude config"
else
  fail "first run should seed successfully"
fi

if cmp -s "$TEST_HOME/.claude/.credentials.json" "$TEST_HOME/.claude-graphify/.credentials.json"; then
  pass "subscription credentials are present byte-for-byte in the dedicated config"
else
  fail "subscription credentials were not copied"
fi

if [ ! -d "$TEST_HOME/.claude-graphify/hooks" ]; then
  pass "stale config-dir hooks are absent"
else
  fail "hooks directory survived the seed"
fi

if node - "$TEST_HOME/.claude-graphify/settings.json" <<'NODE'
const fs = require('fs');
const settings = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
if (settings.disableAllHooks !== true) throw new Error('disableAllHooks is not true');
if (Object.hasOwn(settings, 'hooks')) throw new Error('hooks key survived');
if (Object.hasOwn(settings, 'model')) throw new Error('model key survived');
if (settings.cleanupPeriodDays !== 365) throw new Error('the session history period of the main home was not taken over');
for (const key of Object.keys(settings.env || {})) {
  const upper = key.toUpperCase();
  if (upper.startsWith('ANTHROPIC_') || upper.startsWith('CLAUDE_CODE_USE_') || upper === 'CLAUDE_CODE_OAUTH_TOKEN') throw new Error(`forbidden env key survived: ${key}`);
}
if ((settings.env || {}).KEEP_ME !== 'yes') throw new Error('unrelated env key was lost');
for (const id of ['handover@himmel', 'himmel-ops@himmel', 'qmd@himmel']) {
  if (settings.enabledPlugins[id] !== true) throw new Error(`bare floor plugin is not enabled: ${id}`);
}
if (settings.enabledPlugins['unknown-fixture@tests'] !== false) throw new Error('live unknown plugin was not denied');
for (const [id, enabled] of Object.entries(settings.enabledPlugins)) {
  if (!['handover@himmel', 'himmel-ops@himmel', 'qmd@himmel'].includes(id) && enabled !== false) {
    throw new Error(`non-floor plugin is enabled: ${id}`);
  }
}
NODE
then
  pass "settings strip hooks/reroutes and resolve to the validated bare floor"
else
  fail "seeded settings are not hook-free bare-profile settings"
fi

rm -f "$TEST_HOME/.claude-graphify/.credentials.json"
printf 'legacy-copy\n' > "$TEST_HOME/.claude-graphify/.credentials.json"
chmod 666 "$TEST_HOME/.claude-graphify/.credentials.json"
chmod 640 "$TEST_HOME/.claude/.credentials.json"
printf 'subscription-auth-v2\n' > "$TEST_HOME/.claude/.credentials.json"
printf '{"marker":"reseeded"}\n' > "$TEST_HOME/.claude/settings.json"
touch -t 202001010000 "$TEST_HOME/.claude-graphify/.seeded"
if run_seed \
   && grep -q 'subscription-auth-v2' "$TEST_HOME/.claude-graphify/.credentials.json" \
   && grep -q 'reseeded' "$TEST_HOME/.claude-graphify/settings.json"; then
  pass "stale source credentials/settings trigger an automatic reseed"
else
  fail "stale seed did not refresh credentials and settings"
fi
credential_mode_after="$(stat -c %a "$TEST_HOME/.claude/.credentials.json" 2>/dev/null || stat -f %Lp "$TEST_HOME/.claude/.credentials.json" 2>/dev/null)"
if [ -L "$TEST_HOME/.claude-graphify/.credentials.json" ] && [ "$credential_mode_after" = "640" ]; then
  pass "reseed replaces a loose-mode credentials copy with a link and leaves the source mode alone"
else
  fail "reseed left a loose copy or changed the source mode (source mode=$credential_mode_after)"
fi

DELETED_SETTINGS_HOME="$WS/deleted-settings-home"
setup_home "$DELETED_SETTINGS_HOME"
HOME="$DELETED_SETTINGS_HOME" GRAPHIFY_CLAUDE_CONFIG_DIR="$DELETED_SETTINGS_HOME/.claude-graphify" bash "$HELPER"
touch -t 203001010000 "$DELETED_SETTINGS_HOME/.claude-graphify/.seeded"
deleted_settings_seed_before="$(stat -c %Y "$DELETED_SETTINGS_HOME/.claude-graphify/.seeded" 2>/dev/null || stat -f %m "$DELETED_SETTINGS_HOME/.claude-graphify/.seeded" 2>/dev/null)"
rm -f "$DELETED_SETTINGS_HOME/.claude/settings.json"
deleted_settings_reseed_rc=0
HOME="$DELETED_SETTINGS_HOME" GRAPHIFY_CLAUDE_CONFIG_DIR="$DELETED_SETTINGS_HOME/.claude-graphify" bash "$HELPER" || deleted_settings_reseed_rc=$?
deleted_settings_seed_after="$(stat -c %Y "$DELETED_SETTINGS_HOME/.claude-graphify/.seeded" 2>/dev/null || stat -f %m "$DELETED_SETTINGS_HOME/.claude-graphify/.seeded" 2>/dev/null)"
if [ "$deleted_settings_reseed_rc" -eq 0 ] \
   && [ "$deleted_settings_seed_after" != "$deleted_settings_seed_before" ] \
   && [ ! -f "$DELETED_SETTINGS_HOME/.claude-graphify/.seeded-from-settings" ]; then
  pass "deleting source settings.json triggers one reseed and clears its presence marker"
else
  fail "deleted source settings.json did not trigger a clean reseed (rc=$deleted_settings_reseed_rc mtime=$deleted_settings_seed_before->$deleted_settings_seed_after)"
fi
touch -t 203101010000 "$DELETED_SETTINGS_HOME/.claude-graphify/.seeded"
deleted_settings_no_churn_before="$(stat -c %Y "$DELETED_SETTINGS_HOME/.claude-graphify/.seeded" 2>/dev/null || stat -f %m "$DELETED_SETTINGS_HOME/.claude-graphify/.seeded" 2>/dev/null)"
deleted_settings_third_rc=0
HOME="$DELETED_SETTINGS_HOME" GRAPHIFY_CLAUDE_CONFIG_DIR="$DELETED_SETTINGS_HOME/.claude-graphify" bash "$HELPER" || deleted_settings_third_rc=$?
deleted_settings_no_churn_after="$(stat -c %Y "$DELETED_SETTINGS_HOME/.claude-graphify/.seeded" 2>/dev/null || stat -f %m "$DELETED_SETTINGS_HOME/.claude-graphify/.seeded" 2>/dev/null)"
if [ "$deleted_settings_third_rc" -eq 0 ] \
   && [ "$deleted_settings_no_churn_after" = "$deleted_settings_no_churn_before" ]; then
  pass "deleted source settings.json does not cause repeated reseed churn"
else
  fail "deleted source settings.json kept reseeding (rc=$deleted_settings_third_rc mtime=$deleted_settings_no_churn_before->$deleted_settings_no_churn_after)"
fi

ATOMIC_HOME="$WS/atomic-home"
setup_home "$ATOMIC_HOME"
mkdir -p "$ATOMIC_HOME/.claude-graphify" "$WS/atomic-bin"
ATOMIC_OLD_CREDENTIAL="old-credential-complete"
ATOMIC_OLD_SETTINGS='{"old":true}'
printf '%s\n' "$ATOMIC_OLD_CREDENTIAL" > "$ATOMIC_HOME/.claude-graphify/.credentials.json"
printf '%s\n' "$ATOMIC_OLD_SETTINGS" > "$ATOMIC_HOME/.claude-graphify/settings.json"
printf '0\n' > "$ATOMIC_HOME/.claude-graphify/.seeded"
cat > "$WS/atomic-bin/cp" <<'SH'
#!/usr/bin/env bash
set -u
if [ "$#" -eq 2 ] && [ "$1" = "$ATOMIC_CREDENTIAL_SOURCE" ]; then
  printf 'partial-credential' > "$2"
  if [ "$(cat "$ATOMIC_CREDENTIAL_DEST")" != "$ATOMIC_OLD_CREDENTIAL" ]; then
    : > "$ATOMIC_CREDENTIAL_OBSERVED"
  fi
fi
exec "$REAL_CP" "$@"
SH
cat > "$WS/atomic-bin/node" <<'SH'
#!/usr/bin/env bash
set -u
if [ "$#" -ge 5 ] && [ "$1" = "-e" ]; then
  printf '{"partial":' > "$5"
  if [ "$(cat "$ATOMIC_SETTINGS_DEST")" != "$ATOMIC_OLD_SETTINGS" ]; then
    : > "$ATOMIC_SETTINGS_OBSERVED"
  fi
fi
exec "$REAL_NODE" "$@"
SH
chmod +x "$WS/atomic-bin/cp" "$WS/atomic-bin/node"
REAL_CP="$(command -v cp)"
REAL_NODE="$(command -v node)"
ATOMIC_CREDENTIAL_OBSERVED="$WS/atomic-credential-observed"
ATOMIC_SETTINGS_OBSERVED="$WS/atomic-settings-observed"
atomic_seed_rc=0
HOME="$ATOMIC_HOME" \
GRAPHIFY_CLAUDE_CONFIG_DIR="$ATOMIC_HOME/.claude-graphify" \
PATH="$WS/atomic-bin:$PATH" \
REAL_CP="$REAL_CP" \
REAL_NODE="$REAL_NODE" \
ATOMIC_CREDENTIAL_SOURCE="$ATOMIC_HOME/.claude/.credentials.json" \
ATOMIC_CREDENTIAL_DEST="$ATOMIC_HOME/.claude-graphify/.credentials.json" \
ATOMIC_OLD_CREDENTIAL="$ATOMIC_OLD_CREDENTIAL" \
ATOMIC_CREDENTIAL_OBSERVED="$ATOMIC_CREDENTIAL_OBSERVED" \
ATOMIC_SETTINGS_DEST="$ATOMIC_HOME/.claude-graphify/settings.json" \
ATOMIC_OLD_SETTINGS="$ATOMIC_OLD_SETTINGS" \
ATOMIC_SETTINGS_OBSERVED="$ATOMIC_SETTINGS_OBSERVED" \
bash "$HELPER" || atomic_seed_rc=$?
atomic_settings_rc=0
node -e 'const fs = require("fs"); const settings = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); if (settings.disableAllHooks !== true) process.exit(1);' \
  "$ATOMIC_HOME/.claude-graphify/settings.json" || atomic_settings_rc=$?
atomic_temp_count=0
for artifact in "$ATOMIC_HOME/.claude-graphify"/.*.tmp.*; do
  [ -e "$artifact" ] && atomic_temp_count=$((atomic_temp_count + 1))
done
if [ "$atomic_seed_rc" -eq 0 ] \
   && [ "$atomic_settings_rc" -eq 0 ] \
   && cmp -s "$ATOMIC_HOME/.claude/.credentials.json" "$ATOMIC_HOME/.claude-graphify/.credentials.json" \
   && [ ! -e "$ATOMIC_CREDENTIAL_OBSERVED" ] \
   && [ ! -e "$ATOMIC_SETTINGS_OBSERVED" ] \
   && [ "$atomic_temp_count" -eq 0 ]; then
  pass "reseeding atomically replaces complete credentials/settings without leftover temp files"
else
  fail "reseeding exposed partial config or left temp files (seed=$atomic_seed_rc settings=$atomic_settings_rc temps=$atomic_temp_count)"
fi

NOKC_BIN="$WS/nokc-bin"
mkdir -p "$NOKC_BIN"
printf '#!/usr/bin/env bash\nexit 44\n' > "$NOKC_BIN/security"
chmod +x "$NOKC_BIN/security"
MISSING_HOME="$WS/missing-home"
mkdir -p "$MISSING_HOME/.claude"
printf '{}\n' > "$MISSING_HOME/.claude/settings.json"
if HOME="$MISSING_HOME" GRAPHIFY_CLAUDE_CONFIG_DIR="$MISSING_HOME/.claude-graphify" PATH="$NOKC_BIN:$PATH" bash "$HELPER" >/dev/null 2>&1; then
  fail "missing subscription credentials should fail closed"
else
  if [ ! -f "$MISSING_HOME/.claude-graphify/.seeded" ]; then
    pass "missing subscription credentials fail closed without a sentinel"
  else
    fail "failed seed left a .seeded sentinel"
  fi
fi

HOME="$MISSING_HOME" GRAPHIFY_CLAUDE_CONFIG_DIR="$MISSING_HOME/.claude-graphify" PATH="$NOKC_BIN:$PATH" bash "$HELPER" > "$WS/missing-creds.log" 2>&1
if grep -q 'Keychain' "$WS/missing-creds.log" && grep -q '\.credentials\.json' "$WS/missing-creds.log"; then
  pass "missing credentials message names the Keychain and the file alternative"
else
  fail "missing credentials message does not name the Keychain: $(cat "$WS/missing-creds.log")"
fi

KC_BIN="$WS/kc-bin"
mkdir -p "$KC_BIN"
printf '#!/usr/bin/env bash\necho Darwin\n' > "$KC_BIN/uname"
cat > "$KC_BIN/security" <<'SH'
#!/usr/bin/env bash
[ "$1" = "find-generic-password" ] || exit 2
svc=""; acct=""; acct_n=0; want_pw=0
while [ "$#" -gt 0 ]; do
  case "$1" in -s) svc="$2"; shift ;; -a) acct="$2"; acct_n=$((acct_n + 1)); shift ;; -w) want_pw=1 ;; esac
  shift
done
[ "$svc" = "Claude Code-credentials" ] && [ "$acct_n" -eq 1 ] && [ "$acct" = "$KC_USER" ] && [ "$want_pw" -eq 1 ] || exit 44
[ -f "$KC_FIXTURE" ] || exit 44
cat "$KC_FIXTURE"
SH
chmod +x "$KC_BIN/uname" "$KC_BIN/security"
KC_FIXTURE="$WS/keychain-blob"
printf '{"claudeAiOauth":{"accessToken":"kc-v1"}}\n' > "$KC_FIXTURE"
run_kc_seed() {
  HOME="$KC_HOME" GRAPHIFY_CLAUDE_CONFIG_DIR="$KC_HOME/.claude-graphify" \
    PATH="$KC_BIN:$PATH" KC_FIXTURE="$KC_FIXTURE" KC_USER="${USER:-$(id -un)}" bash "$HELPER"
}

KC_HOME="$WS/kc-home"
setup_home "$KC_HOME"
rm -f "$KC_HOME/.claude/.credentials.json"
kc_rc=0
run_kc_seed > "$WS/kc-seed.log" 2>&1 || kc_rc=$?
kc_mode="$(stat -c %a "$KC_HOME/.claude-graphify/.credentials.json" 2>/dev/null || stat -f %Lp "$KC_HOME/.claude-graphify/.credentials.json" 2>/dev/null)"
if [ "$kc_rc" -eq 0 ] \
   && cmp -s "$KC_FIXTURE" "$KC_HOME/.claude-graphify/.credentials.json" \
   && [ "$kc_mode" = "600" ] \
   && [ -f "$KC_HOME/.claude-graphify/.seeded" ] \
   && [ ! -e "$KC_HOME/.claude/.credentials.json" ]; then
  pass "macOS Keychain credentials seed the dedicated config at mode 600"
else
  fail "Keychain seed failed (rc=$kc_rc mode=$kc_mode): $(cat "$WS/kc-seed.log")"
fi

touch -t 203101010000 "$KC_HOME/.claude-graphify/.seeded"
kc_noop_before="$(stat -c %Y "$KC_HOME/.claude-graphify/.seeded" 2>/dev/null || stat -f %m "$KC_HOME/.claude-graphify/.seeded" 2>/dev/null)"
kc_noop_rc=0
run_kc_seed > /dev/null 2>&1 || kc_noop_rc=$?
kc_noop_after="$(stat -c %Y "$KC_HOME/.claude-graphify/.seeded" 2>/dev/null || stat -f %m "$KC_HOME/.claude-graphify/.seeded" 2>/dev/null)"
if [ "$kc_noop_rc" -eq 0 ] && [ "$kc_noop_before" = "$kc_noop_after" ]; then
  pass "unchanged Keychain credentials do not trigger reseed churn"
else
  fail "unchanged Keychain credentials reseeded or failed (rc=$kc_noop_rc $kc_noop_before -> $kc_noop_after)"
fi

: > "$KC_HOME/.claude-graphify/plugins/marketplaces/live-chunk-marker"
printf '{"claudeAiOauth":{"accessToken":"kc-v2"}}\n' > "$KC_FIXTURE" || exit 2
kc_mid_rc=0
run_kc_seed > "$WS/kc-mid.log" 2>&1 || kc_mid_rc=$?
kc_mid_seeded_after="$(stat -c %Y "$KC_HOME/.claude-graphify/.seeded" 2>/dev/null || stat -f %m "$KC_HOME/.claude-graphify/.seeded" 2>/dev/null)"
kc_mid_mode="$(stat -c %a "$KC_HOME/.claude-graphify/.credentials.json" 2>/dev/null || stat -f %Lp "$KC_HOME/.claude-graphify/.credentials.json" 2>/dev/null)"
if [ "$kc_mid_rc" -eq 0 ] \
   && cmp -s "$KC_FIXTURE" "$KC_HOME/.claude-graphify/.credentials.json" \
   && [ "$kc_mid_mode" = "600" ] \
   && [ -f "$KC_HOME/.claude-graphify/plugins/marketplaces/live-chunk-marker" ] \
   && [ "$kc_noop_after" = "$kc_mid_seeded_after" ] \
   && ! grep -q 'kc-v2' "$WS/kc-mid.log" \
   && ! ls "$KC_HOME/.claude-graphify"/.credentials.json.tmp.* > /dev/null 2>&1; then
  pass "a Keychain rotation refreshes only the login copy, leaving the running profile in place"
else
  fail "a Keychain rotation disturbed the running profile or missed the login (rc=$kc_mid_rc mode=$kc_mid_mode seeded $kc_noop_after -> $kc_mid_seeded_after)"
fi

mv "$KC_FIXTURE" "$WS/kc-expected" || exit 2
: > "$KC_FIXTURE" || exit 2
kc_invalid_rc=0
run_kc_seed > "$WS/kc-invalid.log" 2>&1 || kc_invalid_rc=$?
if [ "$kc_invalid_rc" -eq 4 ] && cmp -s "$WS/kc-expected" "$KC_HOME/.claude-graphify/.credentials.json"; then
  pass "an empty Keychain response fails without overwriting the working copy"
else
  fail "an empty Keychain response replaced the working login or returned the wrong status (rc=$kc_invalid_rc)"
fi
if [ -f "$KC_HOME/.claude-graphify/.seeded" ] && [ -f "$KC_HOME/.claude-graphify/plugins/marketplaces/live-chunk-marker" ]; then
  pass "a failed login refresh keeps the seeded profile and running chunk"
else
  fail "a failed login refresh invalidated the active profile"
fi
if grep -q 'Keychain' "$WS/kc-invalid.log" && grep -q 'log in with Claude Code' "$WS/kc-invalid.log"; then
  pass "a failed login refresh names the Keychain and explains how to log in"
else
  fail "a failed login refresh omitted the Keychain or login instructions"
fi

printf '{"claudeAiOauth":{"accessToken":"file-restored"}}\n' > "$KC_HOME/.claude/.credentials.json"
touch -t 200001010000 "$KC_HOME/.claude/.credentials.json"
kc_restore_rc=0
run_kc_seed > /dev/null 2>&1 || kc_restore_rc=$?
if [ "$kc_restore_rc" -eq 0 ] && cmp -s "$KC_HOME/.claude/.credentials.json" "$KC_HOME/.claude-graphify/.credentials.json"; then
  pass "a restored credentials file with an old mtime replaces Keychain-seeded credentials"
else
  fail "a restored credentials file with an old mtime was ignored (rc=$kc_restore_rc)"
fi
rm -f "$KC_HOME/.claude/.credentials.json"

KC_EMPTY_HOME="$WS/kc-empty-home"
setup_home "$KC_EMPTY_HOME"
rm -f "$KC_EMPTY_HOME/.claude/.credentials.json"
rm -f "$KC_FIXTURE"
kc_empty_rc=0
HOME="$KC_EMPTY_HOME" GRAPHIFY_CLAUDE_CONFIG_DIR="$KC_EMPTY_HOME/.claude-graphify" \
  PATH="$KC_BIN:$PATH" KC_FIXTURE="$KC_FIXTURE" bash "$HELPER" > "$WS/kc-empty.log" 2>&1 || kc_empty_rc=$?
if [ "$kc_empty_rc" -eq 4 ] \
   && grep -q 'Keychain' "$WS/kc-empty.log" \
   && [ ! -f "$KC_EMPTY_HOME/.claude-graphify/.seeded" ] \
   && [ ! -f "$KC_EMPTY_HOME/.claude-graphify/.credentials.json" ]; then
  pass "empty Keychain fails closed with an actionable Keychain message"
else
  fail "empty Keychain did not fail closed (rc=$kc_empty_rc): $(cat "$WS/kc-empty.log")"
fi

LEADING_ZERO_LOCK_HOME="$WS/leading-zero-lock-home"
setup_home "$LEADING_ZERO_LOCK_HOME"
mkdir "$LEADING_ZERO_LOCK_HOME/.claude-graphify.seed-lock"
printf 'temporary-holder\n' > "$LEADING_ZERO_LOCK_HOME/.claude-graphify.seed-lock/owner"
( sleep 1
  rm -f "$LEADING_ZERO_LOCK_HOME/.claude-graphify.seed-lock/owner"
  rmdir "$LEADING_ZERO_LOCK_HOME/.claude-graphify.seed-lock" ) &
leading_zero_holder_pid=$!
leading_zero_lock_rc=0
HOME="$LEADING_ZERO_LOCK_HOME" \
GRAPHIFY_CLAUDE_CONFIG_DIR="$LEADING_ZERO_LOCK_HOME/.claude-graphify" \
CLAUDE_LANE_SEED_LOCK_TIMEOUT=08 \
CLAUDE_LANE_SEED_LOCK_STALE=120 \
bash "$HELPER" > "$WS/leading-zero-lock.log" 2>&1 || leading_zero_lock_rc=$?
wait "$leading_zero_holder_pid"
if [ "$leading_zero_lock_rc" -eq 0 ] \
   && [ -f "$LEADING_ZERO_LOCK_HOME/.claude-graphify/.seeded" ] \
   && [ ! -d "$LEADING_ZERO_LOCK_HOME/.claude-graphify.seed-lock" ]; then
  pass "leading-zero seed-lock timeout is honored as base 10"
else
  fail "leading-zero seed-lock timeout did not wait and seed cleanly (rc=$leading_zero_lock_rc)"
fi

GARBAGE_TIMEOUT_HOME="$WS/garbage-timeout-home"
setup_home "$GARBAGE_TIMEOUT_HOME"
mkdir "$GARBAGE_TIMEOUT_HOME/.claude-graphify.seed-lock"
printf 'temporary-holder\n' > "$GARBAGE_TIMEOUT_HOME/.claude-graphify.seed-lock/owner"
( sleep 1
  rm -f "$GARBAGE_TIMEOUT_HOME/.claude-graphify.seed-lock/owner"
  rmdir "$GARBAGE_TIMEOUT_HOME/.claude-graphify.seed-lock" ) &
garbage_timeout_holder_pid=$!
garbage_timeout_rc=0
HOME="$GARBAGE_TIMEOUT_HOME" \
GRAPHIFY_CLAUDE_CONFIG_DIR="$GARBAGE_TIMEOUT_HOME/.claude-graphify" \
CLAUDE_LANE_SEED_LOCK_TIMEOUT=garbage \
CLAUDE_LANE_SEED_LOCK_STALE=garbage \
bash "$HELPER" > "$WS/garbage-timeout.log" 2>&1 || garbage_timeout_rc=$?
wait "$garbage_timeout_holder_pid"
if [ "$garbage_timeout_rc" -eq 0 ] \
   && [ -f "$GARBAGE_TIMEOUT_HOME/.claude-graphify/.seeded" ] \
   && [ ! -d "$GARBAGE_TIMEOUT_HOME/.claude-graphify.seed-lock" ]; then
  pass "garbage seed-lock values fall back to documented defaults"
else
  fail "garbage seed-lock values did not fall back cleanly (rc=$garbage_timeout_rc)"
fi

MISMATCH_OWNER_HOME="$WS/mismatch-owner-home"
setup_home "$MISMATCH_OWNER_HOME"
cat > "$WS/slow-profile.mjs" <<'NODE'
setTimeout(() => process.stdout.write('{"enabledPlugins":{}}\n'), 500);
NODE
( while [ ! -f "$MISMATCH_OWNER_HOME/.claude-graphify.seed-lock/owner" ]; do sleep 0.01; done
  printf 'replacement-owner\n' > "$MISMATCH_OWNER_HOME/.claude-graphify.seed-lock/owner" ) &
mismatch_owner_writer_pid=$!
mismatch_owner_rc=0
HOME="$MISMATCH_OWNER_HOME" \
GRAPHIFY_CLAUDE_CONFIG_DIR="$MISMATCH_OWNER_HOME/.claude-graphify" \
GRAPHIFY_PLUGIN_PROFILES_BIN="$WS/slow-profile.mjs" \
bash "$HELPER" > "$WS/mismatch-owner.log" 2>&1 || mismatch_owner_rc=$?
wait "$mismatch_owner_writer_pid"
if [ "$mismatch_owner_rc" -eq 0 ] \
   && [ -d "$MISMATCH_OWNER_HOME/.claude-graphify.seed-lock" ] \
   && grep -qx 'replacement-owner' "$MISMATCH_OWNER_HOME/.claude-graphify.seed-lock/owner" \
   && ! grep -q 'WARNING - failed to release seed lock' "$WS/mismatch-owner.log"; then
  pass "mismatched owner release leaves the replacement lock intact and silent"
else
  fail "mismatched owner release changed or warned about the replacement lock (rc=$mismatch_owner_rc)"
fi

FRESH_LOCK_HOME="$WS/fresh-lock-home"
setup_home "$FRESH_LOCK_HOME"
mkdir "$FRESH_LOCK_HOME/.claude-graphify.seed-lock"
printf 'foreign-fresh-owner\n' > "$FRESH_LOCK_HOME/.claude-graphify.seed-lock/owner"
fresh_lock_rc=0
HOME="$FRESH_LOCK_HOME" \
GRAPHIFY_CLAUDE_CONFIG_DIR="$FRESH_LOCK_HOME/.claude-graphify" \
CLAUDE_LANE_SEED_LOCK_TIMEOUT=1 \
CLAUDE_LANE_SEED_LOCK_STALE=120 \
bash "$HELPER" > "$WS/fresh-lock.log" 2>&1 || fresh_lock_rc=$?
if [ "$fresh_lock_rc" -eq 4 ] \
   && [ -d "$FRESH_LOCK_HOME/.claude-graphify.seed-lock" ] \
   && grep -qx 'foreign-fresh-owner' "$FRESH_LOCK_HOME/.claude-graphify.seed-lock/owner"; then
  pass "fresh foreign-owned seed lock times out without being stolen"
else
  fail "fresh foreign-owned seed lock was changed or did not time out (rc=$fresh_lock_rc)"
fi

RELEASE_RACE_DIR="$WS/release-race"
mkdir -p "$RELEASE_RACE_DIR"
awk '/^seed_lock_release\(\)/,/^}/' "$HELPER" > "$RELEASE_RACE_DIR/release-fn.sh"
release_race_rc=0
(
  LOCK="$RELEASE_RACE_DIR/cfg.seed-lock"
  # shellcheck disable=SC2034  # read by the sourced seed_lock_release
  SEED_LOCK_TOKEN="holder-A"
  mkdir "$LOCK"; printf 'holder-A\n' > "$LOCK/owner"
  race_fired=0
  contender_steals() {
    [ "$race_fired" -eq 0 ] || return 0
    race_fired=1
    command mv "$LOCK" "$LOCK.stale.contender" && command rm -rf "$LOCK.stale.contender"
    command mkdir "$LOCK" && printf 'replacement-B\n' > "$LOCK/owner"
  }
  cat() { command cat "$@"; local rc=$?; contender_steals; return $rc; }
  mv() { contender_steals; command mv "$@"; }
  . "$RELEASE_RACE_DIR/release-fn.sh"
  seed_lock_release 1 2> "$RELEASE_RACE_DIR/release.err"
  [ -d "$LOCK" ] && [ "$(command cat "$LOCK/owner")" = "replacement-B" ] \
    && ! command ls -A "$RELEASE_RACE_DIR" | command grep -qv -e '^release-fn.sh$' -e '^release.err$' -e '^cfg.seed-lock$'
) || release_race_rc=$?
if [ "$release_race_rc" -eq 0 ]; then
  pass "holder release interleaved with steal-and-reacquire leaves the replacement lock intact"
else
  fail "holder release destroyed or orphaned the replacement lock (rc=$release_race_rc)"
fi

STALE_LOCK_HOME="$WS/stale-lock-home"
setup_home "$STALE_LOCK_HOME"
mkdir "$STALE_LOCK_HOME/.claude-graphify.seed-lock"
printf 'foreign-stale-owner\n' > "$STALE_LOCK_HOME/.claude-graphify.seed-lock/owner"
touch -t 202001010000 "$STALE_LOCK_HOME/.claude-graphify.seed-lock"
stale_lock_rc=0
HOME="$STALE_LOCK_HOME" \
GRAPHIFY_CLAUDE_CONFIG_DIR="$STALE_LOCK_HOME/.claude-graphify" \
CLAUDE_LANE_SEED_LOCK_TIMEOUT=2 \
CLAUDE_LANE_SEED_LOCK_STALE=1 \
bash "$HELPER" > "$WS/stale-lock.log" 2>&1 || stale_lock_rc=$?
stale_lock_orphan_count=0
for stale_lock_orphan in "$STALE_LOCK_HOME/.claude-graphify.seed-lock.stale."*; do
  [ -e "$stale_lock_orphan" ] && stale_lock_orphan_count=$((stale_lock_orphan_count + 1))
done
if [ "$stale_lock_rc" -eq 0 ] \
   && [ -f "$STALE_LOCK_HOME/.claude-graphify/.seeded" ] \
   && { [ ! -f "$STALE_LOCK_HOME/.claude-graphify.seed-lock/owner" ] \
        || ! grep -qx 'foreign-stale-owner' "$STALE_LOCK_HOME/.claude-graphify.seed-lock/owner"; } \
   && [ "$stale_lock_orphan_count" -eq 0 ]; then
  pass "stale foreign-owned seed lock is stolen and cleaned without orphan dirs"
else
  fail "stale foreign-owned seed lock did not recover cleanly (rc=$stale_lock_rc orphans=$stale_lock_orphan_count)"
fi

CONCURRENT_HOME="$WS/concurrent-home"
setup_home "$CONCURRENT_HOME"
HOME="$CONCURRENT_HOME" GRAPHIFY_CLAUDE_CONFIG_DIR="$CONCURRENT_HOME/.claude-graphify" bash "$HELPER" > "$WS/concurrent-a.log" 2>&1 &
pid_a=$!
HOME="$CONCURRENT_HOME" GRAPHIFY_CLAUDE_CONFIG_DIR="$CONCURRENT_HOME/.claude-graphify" bash "$HELPER" > "$WS/concurrent-b.log" 2>&1 &
pid_b=$!
wait "$pid_a"; rc_a=$?
wait "$pid_b"; rc_b=$?
if [ "$rc_a" -eq 0 ] && [ "$rc_b" -eq 0 ] \
   && [ -f "$CONCURRENT_HOME/.claude-graphify/.seeded" ] \
   && [ ! -d "$CONCURRENT_HOME/.claude-graphify.seed-lock" ]; then
  pass "concurrent first seeds serialize and release the seed lock"
else
  fail "concurrent seeds did not compose (rc=$rc_a/$rc_b): $(cat "$WS/concurrent-a.log" "$WS/concurrent-b.log")"
fi

ROTATE_HOME="$WS/rotate-home"
setup_home "$ROTATE_HOME"
TEST_HOME="$ROTATE_HOME"
run_seed >/dev/null 2>&1 || fail "rotation: initial seed failed"
mkdir -p "$WS/rotate-bin"
cat > "$WS/rotate-bin/claude" <<'SH'
#!/usr/bin/env bash
if cmp -s "$ROTATE_SRC" "$CLAUDE_CONFIG_DIR/.credentials.json"; then
  echo '{"type":"result","is_error":false,"result":"ok"}'
else
  echo '{"type":"result","is_error":true,"result":"Failed to authenticate: stale login copy"}'; exit 1
fi
SH
chmod +x "$WS/rotate-bin/claude"
rotate_results=""
for chunk in 1 2 3 4 5; do
  if [ "$chunk" -eq 3 ]; then printf 'subscription-auth-rotated\n' > "$ROTATE_HOME/.claude/.credentials.json"; fi
  if PATH="$WS/rotate-bin:$PATH" ROTATE_SRC="$ROTATE_HOME/.claude/.credentials.json" \
     CLAUDE_CONFIG_DIR="$ROTATE_HOME/.claude-graphify" claude -p >/dev/null 2>&1; then
    rotate_results="$rotate_results ok"
  else
    rotate_results="$rotate_results fail"
  fi
done
if [ "$rotate_results" = " ok ok ok ok ok" ]; then
  pass "chunks after the source login rotates mid-run still authenticate"
else
  fail "chunks after a mid-run source rotation failed:$rotate_results"
fi
if [ -L "$ROTATE_HOME/.claude-graphify/.credentials.json" ] \
   && [ "$(readlink "$ROTATE_HOME/.claude-graphify/.credentials.json")" = "$ROTATE_HOME/.claude/.credentials.json" ]; then
  pass "the dedicated config dir points at the source credentials instead of copying them"
else
  fail "the dedicated config dir holds its own copy of the credentials"
fi
rotate_mtime_before="$(stat -c %Y "$ROTATE_HOME/.claude-graphify/.seeded" 2>/dev/null || stat -f %m "$ROTATE_HOME/.claude-graphify/.seeded" 2>/dev/null)"
sleep 1
printf 'subscription-auth-rotated-again\n' > "$ROTATE_HOME/.claude/.credentials.json"
rotate_reseed_rc=0
run_seed >/dev/null 2>&1 || rotate_reseed_rc=$?
rotate_mtime_after="$(stat -c %Y "$ROTATE_HOME/.claude-graphify/.seeded" 2>/dev/null || stat -f %m "$ROTATE_HOME/.claude-graphify/.seeded" 2>/dev/null)"
if [ "$rotate_reseed_rc" -eq 0 ] && [ "$rotate_mtime_before" = "$rotate_mtime_after" ]; then
  pass "a rotated source login does not force a reseed"
else
  fail "a rotated source login reseeded the dedicated config dir"
fi

REFRESH="$HERE/refresh-graph-map.sh"
FL_HOME="$WS/fail-line-home"
setup_home "$FL_HOME"
mkdir -p "$FL_HOME/.himmel" "$WS/fl-bin" "$WS/fl-corpus" "$WS/fl-maps" "$WS/fl-tmp"
printf '{"graphify":{"semantic_api_ok":true}}\n' > "$FL_HOME/.himmel/config.json"
printf '# x\n' > "$WS/fl-corpus/x.md"
cat > "$WS/fl-bin/graphify" <<'SH'
#!/usr/bin/env bash
[ "$1" != "--version" ] || { echo "graphify 0.9.93"; exit 0; }
echo "[graphify] chunk 1/1 failed: claude -p exited 1: Warning: this workspace has not been trusted"
echo "[graphify] all semantic chunks failed for backend 'claude-cli'"
exit 1
SH
cat > "$WS/fl-bin/claude" <<'SH'
#!/usr/bin/env bash
echo '{"type":"result","is_error":true,"result":"Failed to authenticate: OAuth session expired and could not be refreshed"}'; exit 1
SH
chmod +x "$WS/fl-bin/graphify" "$WS/fl-bin/claude"
fl_out="$( env -u ANTHROPIC_BASE_URL -u ANTHROPIC_API_KEY HOME="$FL_HOME" TMPDIR="$WS/fl-tmp" GRAPHIFY_LEDGER="$WS/fl-ledger.jsonl" \
  CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_CACHE="$WS/fl-no-cache.json" \
  GRAPHIFY_MAP_BIN="$WS/fl-bin/graphify" PATH="$WS/fl-bin:$PATH" GRAPHIFY_CLAUDE_CONFIG_DIR="$FL_HOME/.claude-graphify" \
  bash "$REFRESH" --name flcause --corpus-root "$WS/fl-corpus" --backend claude-cli \
  --maps-dir "$WS/fl-maps" --title "Fail Line" --slug fail-line --corpus-tag flcause 2>&1 )"
if printf '%s\n' "$fl_out" | grep -q 'chunk failed: the Claude call reports: .*OAuth session expired'; then
  pass "a failed chunk is followed by the claude -p error text"
else
  fail "no chunk failure line carried the claude -p error text: $fl_out"
fi

if [ "$FAILS" -ne 0 ]; then
  echo "$FAILS FAILURES"
  exit 1
fi
echo "ALL PASS"
