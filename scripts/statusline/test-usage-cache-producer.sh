#!/usr/bin/env bash
# Test for scripts/statusline/usage-cache-producer.sh.
# shellcheck disable=SC2034  # PRODUCER/mtime used inside eval'd test body strings
# shellcheck disable=SC2016  # single-quoted test body strings intentionally contain $
# shellcheck disable=SC2317  # helper fns called indirectly via eval inside run_test
# shellcheck disable=SC2329  # same as SC2317 (alias in newer shellcheck versions)
set -uo pipefail

STATUSLINE_DIR="$(cd "$(dirname "$0")" && pwd)"
PRODUCER="$STATUSLINE_DIR/usage-cache-producer.sh"

command -v jq >/dev/null 2>&1 || { echo "FATAL: jq required for this test"; exit 1; }

SUITE_TMP=$(mktemp -d)
export TMPDIR="$SUITE_TMP"
trap 'rm -rf "$SUITE_TMP"' EXIT
export CLAUDE_USAGE_PROBE_BIN="$SUITE_TMP/no-such-claude"

_failures=0

run_test() {
  local name="$1" body="$2"
  local rc=0
  ( eval "$body" ) || rc=$?
  if [ "$rc" -eq 0 ]; then
    printf '  PASS  %s\n' "$name"
  else
    printf '  FAIL  %s (subshell rc=%s)\n' "$name" "$rc"
    _failures=$((_failures + 1))
  fi
}

mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0; }

run_test "(1) stdin WITH rate_limits -> consumer cache mirrors five_hour/seven_day" '
  W=$(mktemp -d); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD;
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":63.4,\"resets_at\":\"2026-07-06T18:00:00Z\"},\"seven_day\":{\"utilization\":12.7,\"resets_at\":\"2026-07-10T00:00:00Z\"}}}" \
    | bash "$PRODUCER";
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "63.4" ] || exit 1;
  [ "$(jq -r ".five_hour.resets_at" "$CLAUDE_USAGE_CACHE")" = "2026-07-06T18:00:00Z" ] || exit 1;
  [ "$(jq -r ".seven_day.utilization" "$CLAUDE_USAGE_CACHE")" = "12.7" ] || exit 1;
  [ "$(jq -r ".seven_day.resets_at" "$CLAUDE_USAGE_CACHE")" = "2026-07-10T00:00:00Z" ] || exit 1;
'

run_test "(2) same run -> hud snapshot exactly-2-keys + rounded used_percentage + updated_at" '
  W=$(mktemp -d); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD;
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":63.4,\"resets_at\":\"2026-07-06T18:00:00Z\"},\"seven_day\":{\"utilization\":12.7,\"resets_at\":\"2026-07-10T00:00:00Z\"}}}" \
    | bash "$PRODUCER";
  [ "$(jq -r ".five_hour|keys|sort|join(\",\")" "$HUD_USAGE_SNAPSHOT")" = "resets_at,used_percentage" ] || exit 1;
  [ "$(jq -r ".seven_day|keys|length" "$HUD_USAGE_SNAPSHOT")" = "2" ] || exit 1;
  [ "$(jq -r ".five_hour.used_percentage" "$HUD_USAGE_SNAPSHOT")" = "63" ] || exit 1;
  [ "$(jq -r ".seven_day.used_percentage" "$HUD_USAGE_SNAPSHOT")" = "13" ] || exit 1;
  u=$(jq -r ".updated_at // empty" "$HUD_USAGE_SNAPSHOT"); [ -n "$u" ] || exit 1;
'

run_test "(3) no rate_limits + stubbed OAuth -> fetched primary wins, missing primary falls back, hud gains balance_label" '
  W=$(mktemp -d); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  printf "%s" "{\"five_hour\":{\"utilization\":40,\"resets_at\":\"R5\"},\"seven_day\":{\"utilization\":8,\"resets_at\":\"R7\"},\"extra_usage\":{}}" > "$CLAUDE_USAGE_CACHE";
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "[ -n \"\${OAUTH_MARKER:-}\" ] \&\& : > \"\$OAUTH_MARKER\"" "cat <<JSON" "{\"five_hour\":{\"utilization\":99},\"extra_usage\":{\"is_enabled\":true,\"used_credits\":350,\"monthly_limit\":5000,\"utilization\":7}}" "JSON" > "$stub";
  export OAUTH_MARKER="$W/marker"; chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  printf "%s" "{\"model\":{\"display_name\":\"Claude\"}}" | bash "$PRODUCER";
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "99" ] || exit 1;
  [ "$(jq -r ".seven_day.utilization" "$CLAUDE_USAGE_CACHE")" = "8" ] || exit 1;
  jq -e ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE" >/dev/null && exit 1;
  [ "$(jq -r ".extra_usage.used_credits" "$CLAUDE_USAGE_CACHE")" = "350" ] || exit 1;
  bl=$(jq -r ".balance_label // empty" "$HUD_USAGE_SNAPSHOT"); [ -n "$bl" ] || exit 1;
'

run_test "(3b) extra_usage-only fetch does NOT stamp primaries_refreshed_at" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-3b.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  printf "%s" "{\"five_hour\":{\"utilization\":40},\"seven_day\":{\"utilization\":8},\"extra_usage\":{}}" > "$CLAUDE_USAGE_CACHE";
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"extra_usage\":{\"utilization\":7}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  printf "%s" "{\"model\":{\"display_name\":\"Claude\"}}" | bash "$PRODUCER";
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "40" ] || exit 1;
  jq -e ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE" >/dev/null && exit 1;
  exit 0;
'

run_test "(3c) extra_usage-only fetch preserves primaries_refreshed_at" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-3c.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  printf "%s" "{\"five_hour\":{\"utilization\":40},\"seven_day\":{\"utilization\":8},\"extra_usage\":{},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"extra_usage\":{\"utilization\":7}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  printf "%s" "{\"model\":{\"display_name\":\"Claude\"}}" | bash "$PRODUCER";
  [ "$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE")" = "1234567890" ] || exit 1;
'

run_test "(3d) empty fetched window preserves prior utilization" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-3d.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  printf "%s" "{\"five_hour\":{\"utilization\":40},\"seven_day\":{\"utilization\":8},\"extra_usage\":{}}" > "$CLAUDE_USAGE_CACHE";
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  printf "%s" "{\"model\":{\"display_name\":\"Claude\"}}" | bash "$PRODUCER";
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "40" ] || exit 1;
'

run_test "(3e) thin five_hour fetch keeps prior reset/dollars and partial-fetch provenance" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-fields.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  printf "%s" "{\"five_hour\":{\"utilization\":40,\"resets_at\":\"R5\",\"used_dollars\":12},\"seven_day\":{\"utilization\":8,\"resets_at\":\"R7\",\"limit_dollars\":100},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":0}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  bash "$PRODUCER" </dev/null;
  jq -e ".five_hour == {utilization:0,resets_at:\"R5\",used_dollars:12} and .seven_day == {utilization:8,resets_at:\"R7\",limit_dollars:100}" "$CLAUDE_USAGE_CACHE" || exit 1;
  [ "$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE")" = "1234567890" ] || exit 1;
'

run_test "(3f) thin seven_day fetch keeps prior reset/dollars; two valid fetched primaries refresh provenance and HUD stays two-key" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-fields.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  printf "%s" "{\"five_hour\":{\"utilization\":40,\"resets_at\":\"R5\",\"used_dollars\":12},\"seven_day\":{\"utilization\":8,\"resets_at\":\"R7\",\"limit_dollars\":100},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  before=$(date +%s); bash "$PRODUCER" </dev/null;
  jq -e ".seven_day == {utilization:20,resets_at:\"R7\",limit_dollars:100}" "$CLAUDE_USAGE_CACHE" || exit 1;
  stamp=$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE");
  [ "$stamp" -ge "$before" ] && [ "$stamp" -le "$(date +%s)" ] || exit 1;
  jq -e ".five_hour == {used_percentage:10,resets_at:\"R5\"} and .seven_day == {used_percentage:20,resets_at:\"R7\"}" "$HUD_USAGE_SNAPSHOT" || exit 1;
'

run_test "(3g) complete OAuth windows replace every fetched key and refresh provenance" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-fields.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  prior="{\"utilization\":40,\"resets_at\":\"old\",\"limit_dollars\":100,\"used_dollars\":40,\"remaining_dollars\":60}";
  printf "%s" "{\"five_hour\":$prior,\"seven_day\":$prior,\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
  five="{\"utilization\":10,\"resets_at\":\"new5\",\"limit_dollars\":200,\"used_dollars\":20,\"remaining_dollars\":180}";
  seven="{\"utilization\":20,\"resets_at\":\"new7\",\"limit_dollars\":300,\"used_dollars\":60,\"remaining_dollars\":240}";
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":$five,\"seven_day\":$seven}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  before=$(date +%s); bash "$PRODUCER" </dev/null;
  jq -e --argjson five "$five" --argjson seven "$seven" ".five_hour == \$five and .seven_day == \$seven" "$CLAUDE_USAGE_CACHE" || exit 1;
  stamp=$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE");
  [ "$stamp" -ge "$before" ] && [ "$stamp" -le "$(date +%s)" ] || exit 1;
'

run_test "(3h) explicit fetched null wins over prior reset/dollars in either primary" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-fields.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  prior="{\"utilization\":40,\"resets_at\":\"old\",\"used_dollars\":12}";
  printf "%s" "{\"five_hour\":$prior,\"seven_day\":$prior}" > "$CLAUDE_USAGE_CACHE";
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":10,\"resets_at\":null,\"used_dollars\":null},\"seven_day\":{\"utilization\":20,\"resets_at\":null,\"used_dollars\":null}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  bash "$PRODUCER" </dev/null;
  jq -e ".five_hour == {utilization:10,resets_at:null,used_dollars:null} and .seven_day == {utilization:20,resets_at:null,used_dollars:null}" "$CLAUDE_USAGE_CACHE" || exit 1;
'

run_test "(3i) thin OAuth windows never carry fields across known accounts" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-fields.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-current\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  prior="{\"utilization\":40,\"resets_at\":\"other-account-reset\",\"used_dollars\":12}";
  printf "%s" "{\"account\":\"different-account\",\"five_hour\":$prior,\"seven_day\":$prior,\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  bash "$PRODUCER" </dev/null;
  jq -e ".five_hour == {utilization:10} and .seven_day == {utilization:20} and (.account != null and .account != \"different-account\")" "$CLAUDE_USAGE_CACHE" || exit 1;
'

run_test "(3j) missing or null fetched utilization ignores the whole window and preserves provenance" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-fields.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  prior="{\"utilization\":40,\"resets_at\":\"old\",\"used_dollars\":12}";
  printf "%s" "{\"five_hour\":$prior,\"seven_day\":$prior,\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"resets_at\":\"ignored\"},\"seven_day\":{\"utilization\":null,\"resets_at\":\"ignored\"}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  bash "$PRODUCER" </dev/null;
  jq -e --argjson prior "$prior" ".five_hour == \$prior and .seven_day == \$prior and .primaries_refreshed_at == 1234567890" "$CLAUDE_USAGE_CACHE" || exit 1;
'

run_test "(3k) valid OAuth windows replace malformed same-account primaries without losing a healthy sibling" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-fields.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-current\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  export USAGE_FORCE_REFRESH=1;
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":1},\"seven_day\":{\"utilization\":2}}}" | bash "$PRODUCER";
  acct=$(jq -er ".account" "$CLAUDE_USAGE_CACHE") || exit 1;
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  for window in five_hour seven_day; do
    for malformed in "\"corrupt\"" "[]" "42" "true"; do
      jq -n --arg acct "$acct" --arg window "$window" --argjson malformed "$malformed" \
        "{account:\$acct,five_hour:{utilization:1,resets_at:\"old\"},seven_day:{utilization:2,resets_at:\"old\"},primaries_refreshed_at:1234567890} | .[\$window] = \$malformed" > "$CLAUDE_USAGE_CACHE" || exit 1;
      before=$(date +%s); bash "$PRODUCER" </dev/null;
      jq -e --arg acct "$acct" --arg window "$window" \
        ".account == \$acct and .five_hour == ({utilization:10} + (if \$window == \"five_hour\" then {} else {resets_at:\"old\"} end)) and .seven_day == ({utilization:20} + (if \$window == \"seven_day\" then {} else {resets_at:\"old\"} end))" "$CLAUDE_USAGE_CACHE" || exit 1;
      stamp=$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE");
      [ "$stamp" -ge "$before" ] && [ "$stamp" -le "$(date +%s)" ] || exit 1;
    done;
  done;
'

run_test "(4) atomicity: temp+mv pattern present AND cache intact after failing OAuth stub (no partial/tmp file)" '
  W=$(mktemp -d); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  grep -q "mv -f" "$PRODUCER" || exit 1;
  grep -q "\.tmp" "$PRODUCER" || exit 1;
  good="{\"five_hour\":{\"utilization\":55,\"resets_at\":\"RR\"},\"seven_day\":{\"utilization\":9,\"resets_at\":\"RR7\"},\"extra_usage\":{}}";
  printf "%s" "$good" > "$CLAUDE_USAGE_CACHE";
  fstub="$W/failstub.sh"; printf "%s\n" "#!/usr/bin/env bash" "echo not-json-{{" > "$fstub";
  chmod +x "$fstub"; export USAGE_OAUTH_CMD="$fstub";
  printf "%s" "{\"model\":{}}" | bash "$PRODUCER";
  [ "$(cat "$CLAUDE_USAGE_CACHE")" = "$good" ] || exit 1;
  ls "$W"/*.tmp >/dev/null 2>&1 && exit 1;
  ls "$W"/cache.json.?????? >/dev/null 2>&1 && exit 1;
  ls "$W"/hud.json.?????? >/dev/null 2>&1 && exit 1;
  exit 0;
'

run_test "(5a) TTL throttle: fresh consumer cache (within USAGE_CACHE_TTL) is NOT rewritten on rates path" '
  W=$(mktemp -d); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD;
  seed="{\"five_hour\":{\"utilization\":1,\"resets_at\":\"X\"},\"seven_day\":{\"utilization\":1,\"resets_at\":\"Y\"},\"extra_usage\":{}}";
  printf "%s" "$seed" > "$CLAUDE_USAGE_CACHE";
  m1=$(mtime "$CLAUDE_USAGE_CACHE");
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":63.4,\"resets_at\":\"Z\"}}}" | bash "$PRODUCER";
  m2=$(mtime "$CLAUDE_USAGE_CACHE");
  [ "$(cat "$CLAUDE_USAGE_CACHE")" = "$seed" ] || exit 1;
  [ "$m1" = "$m2" ] || exit 1;
'

run_test "(5b) OAuth throttle: fresh oauth_checked_at -> stub NOT invoked (marker absent)" '
  W=$(mktemp -d); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  now=$(date +%s);
  printf "%s" "{\"five_hour\":{\"utilization\":40,\"resets_at\":\"R5\"},\"seven_day\":{\"utilization\":8,\"resets_at\":\"R7\"},\"extra_usage\":{\"is_enabled\":true},\"oauth_checked_at\":$now}" > "$CLAUDE_USAGE_CACHE";
  stub="$W/stub.sh"; export OAUTH_MARKER="$W/marker";
  printf "%s\n" "#!/usr/bin/env bash" ": > \"\$OAUTH_MARKER\"" "echo {}" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  printf "%s" "{\"model\":{}}" | bash "$PRODUCER";
  [ -e "$OAUTH_MARKER" ] && exit 1;
  exit 0;
'

run_test "(5c) OAuth throttle: stale oauth_checked_at -> stub IS invoked (marker present)" '
  W=$(mktemp -d); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  now=$(date +%s); old=$((now - 4000));
  printf "%s" "{\"five_hour\":{\"utilization\":40,\"resets_at\":\"R5\"},\"seven_day\":{\"utilization\":8,\"resets_at\":\"R7\"},\"extra_usage\":{\"is_enabled\":true},\"oauth_checked_at\":$old}" > "$CLAUDE_USAGE_CACHE";
  stub="$W/stub.sh"; export OAUTH_MARKER="$W/marker";
  printf "%s\n" "#!/usr/bin/env bash" ": > \"\$OAUTH_MARKER\"" "echo '"'"'{\"extra_usage\":{\"is_enabled\":true,\"used_credits\":100,\"monthly_limit\":5000}}'"'"'" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  printf "%s" "{\"model\":{}}" | bash "$PRODUCER";
  [ -e "$OAUTH_MARKER" ] || exit 1;
  exit 0;
'

run_test "(6) shape guard: five_hour/seven_day are JSON objects on the no-rates path" '
  W=$(mktemp -d); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "echo '"'"'{\"extra_usage\":{\"is_enabled\":true,\"used_credits\":10,\"monthly_limit\":100}}'"'"'" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  printf "%s" "{\"model\":{}}" | bash "$PRODUCER";
  [ "$(jq -r ".five_hour|type" "$CLAUDE_USAGE_CACHE")" = "object" ] || exit 1;
  [ "$(jq -r ".seven_day|type" "$CLAUDE_USAGE_CACHE")" = "object" ] || exit 1;
'

run_test "(7) static no-spawn: no background/disown in producer" '
  ! grep -Eq "&[[:space:]]*disown|\([^)]*&[[:space:]]*\)" "$PRODUCER";
'

run_test "(8) seven_day-only rate_limits still mirrors (CR codex-1); the absent five_hour is an empty window, not carried" '
  W=$(mktemp -d); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD;
  printf "%s" "{\"five_hour\":{\"utilization\":33,\"resets_at\":\"R5\"},\"seven_day\":{\"utilization\":1,\"resets_at\":\"old\"},\"extra_usage\":{}}" > "$CLAUDE_USAGE_CACHE";
  export USAGE_CACHE_TTL=0;
  printf "%s" "{\"rate_limits\":{\"seven_day\":{\"utilization\":21.5,\"resets_at\":\"2026-07-10T00:00:00Z\"}}}" | bash "$PRODUCER";
  [ "$(jq -r ".seven_day.utilization" "$CLAUDE_USAGE_CACHE")" = "21.5" ] || exit 1;
  jq -e ".five_hour == {}" "$CLAUDE_USAGE_CACHE" >/dev/null || exit 1;
'

run_test "(9) both stdin windows stamp primaries_refreshed_at=now, and bank-preflight PROCEEDs on the result" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-9.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-9\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD;
  before=$(date +%s);
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":23,\"resets_at\":\"R5\"},\"seven_day\":{\"utilization\":46,\"resets_at\":\"R7\"}}}" | bash "$PRODUCER";
  stamp=$(jq -r ".primaries_refreshed_at // empty" "$CLAUDE_USAGE_CACHE");
  [ -n "$stamp" ] || exit 1;
  [ "$stamp" -ge "$before" ] && [ "$stamp" -le "$(( $(date +%s) + 1 ))" ] || exit 1;
  noflt="$W/no-fleet-ps.sh"; printf "%s\n" "#!/usr/bin/env bash" "true" > "$noflt"; chmod +x "$noflt";
  v=$(CADENCE_USAGE_CACHE="$CLAUDE_USAGE_CACHE" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" \
      CADENCE_USAGE_WORKER=test3364 FLEET_PS_CMD="$noflt" bash "$STATUSLINE_DIR/../lib/usage-preflight.sh" </dev/null 2>/dev/null | tail -n1);
  [ "$v" = "PROCEED" ] || exit 1;
'

run_test "(9b) both stdin windows refresh a stale prior stamp" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-9b.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD; export USAGE_CACHE_TTL=0;
  printf "%s" "{\"five_hour\":{\"utilization\":1},\"seven_day\":{\"utilization\":1},\"extra_usage\":{},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":23},\"seven_day\":{\"utilization\":46}}}" | bash "$PRODUCER";
  [ "$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE")" != "1234567890" ] || exit 1;
  [ "$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE")" -gt 1234567890 ] || exit 1;
'

run_test "(9c) a stdin payload with no valid seven_day carries the prior stamp; with no prior stamp none is invented" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-9c.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD; export USAGE_CACHE_TTL=0;
  printf "%s" "{\"five_hour\":{\"utilization\":33},\"seven_day\":{\"utilization\":1},\"extra_usage\":{},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":12}}}" | bash "$PRODUCER";
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "12" ] || exit 1;
  [ "$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE")" = "1234567890" ] || exit 1;
  printf "%s" "{\"five_hour\":{\"utilization\":33},\"seven_day\":{\"utilization\":1},\"extra_usage\":{}}" > "$CLAUDE_USAGE_CACHE";
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":12}}}" | bash "$PRODUCER";
  jq -e "has(\"primaries_refreshed_at\") | not" "$CLAUDE_USAGE_CACHE" >/dev/null || exit 1;
  exit 0;
'

run_test "(10) rates path stamps account (16-hex hash, never the raw uuid)/derived_at/produced_by" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-10.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-A\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD;
  before=$(date +%s);
  printf "%s" "{\"session_id\":\"sess-10\",\"rate_limits\":{\"five_hour\":{\"utilization\":63.4,\"resets_at\":\"Z\"}}}" | bash "$PRODUCER";
  acct=$(jq -r ".account // empty" "$CLAUDE_USAGE_CACHE"); [ -n "$acct" ] || exit 1;
  [ "$acct" != "uuid-account-A" ] || exit 1;
  [[ "$acct" =~ ^[0-9a-f]{16}$ ]] || exit 1;
  derived=$(jq -r ".derived_at // empty" "$CLAUDE_USAGE_CACHE");
  [ -n "$derived" ] && [ "$derived" -ge "$before" ] || exit 1;
  produced_by=$(jq -r ".produced_by // empty" "$CLAUDE_USAGE_CACHE");
  [[ "$produced_by" =~ ^[^:]+:[0-9]+$ ]] || exit 1;
'

run_test "(11) oauth path stamps account/derived_at/produced_by too" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-11.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-B\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  printf "%s" "{\"session_id\":\"sess-11\",\"model\":{}}" | bash "$PRODUCER";
  acct=$(jq -r ".account // empty" "$CLAUDE_USAGE_CACHE"); [ -n "$acct" ] || exit 1;
  [[ "$acct" =~ ^[0-9a-f]{16}$ ]] || exit 1;
  jq -e ".derived_at" "$CLAUDE_USAGE_CACHE" >/dev/null || exit 1;
  jq -e ".produced_by" "$CLAUDE_USAGE_CACHE" >/dev/null || exit 1;
'

run_test "(12) a session keeps stamping its FIRST-seen identity after ~/.claude.json flips mid-session; a NEW session picks up the current one" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-12.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-A\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD; export USAGE_CACHE_TTL=0;
  printf "%s" "{\"session_id\":\"sess-S\",\"rate_limits\":{\"five_hour\":{\"utilization\":10,\"resets_at\":\"R\"}}}" | bash "$PRODUCER";
  acct_first=$(jq -r ".account" "$CLAUDE_USAGE_CACHE");
  [ -n "$acct_first" ] && [ "$acct_first" != "null" ] || exit 1;
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-B\"}}" > "$HOME/.claude.json";
  printf "%s" "{\"session_id\":\"sess-S\",\"rate_limits\":{\"five_hour\":{\"utilization\":11,\"resets_at\":\"R\"}}}" | bash "$PRODUCER";
  acct_second=$(jq -r ".account" "$CLAUDE_USAGE_CACHE");
  [ "$acct_second" = "$acct_first" ] || exit 1;
  printf "%s" "{\"session_id\":\"sess-T\",\"rate_limits\":{\"five_hour\":{\"utilization\":12,\"resets_at\":\"R\"}}}" | bash "$PRODUCER";
  acct_new_session=$(jq -r ".account" "$CLAUDE_USAGE_CACHE");
  [ "$acct_new_session" != "$acct_first" ] || exit 1;
'

run_test "(13) no readable ~/.claude.json -> account stamped null (UNKNOWN), never fabricated" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-13.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD;
  printf "%s" "{\"session_id\":\"sess-13\",\"rate_limits\":{\"five_hour\":{\"utilization\":10,\"resets_at\":\"R\"}}}" | bash "$PRODUCER";
  jq -e "has(\"account\")" "$CLAUDE_USAGE_CACHE" >/dev/null || exit 1;
  [ "$(jq -r ".account" "$CLAUDE_USAGE_CACHE")" = "null" ] || exit 1;
'

run_test "(14) CR (panel round 1, codex-1): a partial window is NOT carried forward from a cache stamped for a DIFFERENT known account" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-14.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-A\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD; export USAGE_CACHE_TTL=0;
  printf "%s" "{\"session_id\":\"sess-A\",\"rate_limits\":{\"five_hour\":{\"utilization\":33,\"resets_at\":\"R5\"}}}" | bash "$PRODUCER";
  acct_a=$(jq -r ".account" "$CLAUDE_USAGE_CACHE"); [ -n "$acct_a" ] && [ "$acct_a" != "null" ] || exit 1;
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-B\"}}" > "$HOME/.claude.json";
  printf "%s" "{\"session_id\":\"sess-B\",\"rate_limits\":{\"seven_day\":{\"utilization\":21.5,\"resets_at\":\"R7\"}}}" | bash "$PRODUCER";
  acct_b=$(jq -r ".account" "$CLAUDE_USAGE_CACHE"); [ "$acct_b" != "$acct_a" ] || exit 1;
  [ "$(jq -r ".seven_day.utilization" "$CLAUDE_USAGE_CACHE")" = "21.5" ] || exit 1;
  [ "$(jq -r ".five_hour" "$CLAUDE_USAGE_CACHE")" = "{}" ] || exit 1;
'

run_test "(15) CR (panel round 2, codex-1): a legacy cache with NO account field is not relabeled under a known current identity" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-15.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-C\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD; export USAGE_CACHE_TTL=0;
  printf "%s" "{\"five_hour\":{\"utilization\":33,\"resets_at\":\"R5\"},\"seven_day\":{\"utilization\":1,\"resets_at\":\"old\"},\"extra_usage\":{}}" > "$CLAUDE_USAGE_CACHE";
  printf "%s" "{\"session_id\":\"sess-C\",\"rate_limits\":{\"seven_day\":{\"utilization\":21.5,\"resets_at\":\"R7\"}}}" | bash "$PRODUCER";
  acct=$(jq -r ".account" "$CLAUDE_USAGE_CACHE"); [ -n "$acct" ] && [ "$acct" != "null" ] || exit 1;
  [ "$(jq -r ".seven_day.utilization" "$CLAUDE_USAGE_CACHE")" = "21.5" ] || exit 1;
  [ "$(jq -r ".five_hour" "$CLAUDE_USAGE_CACHE")" = "{}" ] || exit 1;
'

run_test "(16) CR (panel round 4, codex-1): a session whose FIRST render finds no identity stays pinned UNKNOWN even after the identity becomes available; a NEW session picks up the now-available one" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-16.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD; export USAGE_CACHE_TTL=0;
  printf "%s" "{\"session_id\":\"sess-U\",\"rate_limits\":{\"five_hour\":{\"utilization\":10,\"resets_at\":\"R\"}}}" | bash "$PRODUCER";
  [ "$(jq -r ".account" "$CLAUDE_USAGE_CACHE")" = "null" ] || exit 1;
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-D\"}}" > "$HOME/.claude.json";
  printf "%s" "{\"session_id\":\"sess-U\",\"rate_limits\":{\"five_hour\":{\"utilization\":11,\"resets_at\":\"R\"}}}" | bash "$PRODUCER";
  [ "$(jq -r ".account" "$CLAUDE_USAGE_CACHE")" = "null" ] || exit 1;
  printf "%s" "{\"session_id\":\"sess-V\",\"rate_limits\":{\"five_hour\":{\"utilization\":12,\"resets_at\":\"R\"}}}" | bash "$PRODUCER";
  acct_new=$(jq -r ".account" "$CLAUDE_USAGE_CACHE"); [ -n "$acct_new" ] && [ "$acct_new" != "null" ] || exit 1;
'

run_test "(17) CR (panel round 8, codex-1): OAuth fetch is skipped, not mislabeled, when ~/.claude.json flips mid-session" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-17.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-A\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  export USAGE_OAUTH_TTL=0;
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  printf "%s" "{\"session_id\":\"sess-17\",\"model\":{}}" | bash "$PRODUCER";
  acct_first=$(jq -r ".account" "$CLAUDE_USAGE_CACHE"); [ -n "$acct_first" ] && [ "$acct_first" != "null" ] || exit 1;
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "10" ] || exit 1;
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-B\"}}" > "$HOME/.claude.json";
  stub2="$W/stub2.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":99},\"seven_day\":{\"utilization\":88}}" "JSON" > "$stub2";
  chmod +x "$stub2"; export USAGE_OAUTH_CMD="$stub2";
  printf "%s" "{\"session_id\":\"sess-17\",\"model\":{}}" | bash "$PRODUCER";
  acct_second=$(jq -r ".account" "$CLAUDE_USAGE_CACHE");
  [ "$acct_second" = "$acct_first" ] || exit 1;
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "10" ] || exit 1;
'

run_test "(18) CR (panel round 9, codex-2): OAuth fetch is skipped, not mislabeled, when the on-disk identity becomes unreadable mid-session" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-18.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-A\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  export USAGE_OAUTH_TTL=0;
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  printf "%s" "{\"session_id\":\"sess-18\",\"model\":{}}" | bash "$PRODUCER";
  acct_first=$(jq -r ".account" "$CLAUDE_USAGE_CACHE"); [ -n "$acct_first" ] && [ "$acct_first" != "null" ] || exit 1;
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "10" ] || exit 1;
  rm -f "$HOME/.claude.json";
  stub2="$W/stub2.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":99},\"seven_day\":{\"utilization\":88}}" "JSON" > "$stub2";
  chmod +x "$stub2"; export USAGE_OAUTH_CMD="$stub2";
  printf "%s" "{\"session_id\":\"sess-18\",\"model\":{}}" | bash "$PRODUCER";
  acct_second=$(jq -r ".account" "$CLAUDE_USAGE_CACHE");
  [ "$acct_second" = "$acct_first" ] || exit 1;
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "10" ] || exit 1;
'

run_test "(18b) an identity flip DURING the OAuth fetch discards the fetched numbers instead of stamping them under the pinned account" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-18b.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-A\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  export USAGE_OAUTH_TTL=0;
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  printf "%s" "{\"session_id\":\"sess-18b\",\"model\":{}}" | bash "$PRODUCER";
  acct_first=$(jq -r ".account" "$CLAUDE_USAGE_CACHE"); [ -n "$acct_first" ] && [ "$acct_first" != "null" ] || exit 1;
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "10" ] || exit 1;
  stub2="$W/stub2.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat > \"\$HOME/.claude.json\" <<JSON" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-B\"}}" "JSON" "cat <<JSON" "{\"five_hour\":{\"utilization\":99},\"seven_day\":{\"utilization\":88}}" "JSON" > "$stub2";
  chmod +x "$stub2"; export USAGE_OAUTH_CMD="$stub2";
  err=$(printf "%s" "{\"session_id\":\"sess-18b\",\"model\":{}}" | bash "$PRODUCER" 2>&1 >/dev/null);
  [ "$(jq -r ".account" "$CLAUDE_USAGE_CACHE")" = "$acct_first" ] || exit 1;
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "10" ] || exit 1;
  grep -q "on-disk account identity changed during the OAuth fetch" <<< "$err" || exit 1;
'

run_test "(18c) a forced refresh after an account swap ignores the session pin and writes the new account with an empty five_hour; stdin rates stay pinned" '
  W=$(mktemp -d -t usage-cache-producer-18c.XXXXXX) || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  . "$STATUSLINE_DIR/../lib/usage-cache-identity.sh";
  stub="$W/stub.sh"; export USAGE_OAUTH_CMD="$stub";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{},\"seven_day\":{\"utilization\":0,\"resets_at\":\"R7\"}}" "JSON" > "$stub"; chmod +x "$stub";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-A\"}}" > "$HOME/.claude.json";
  old=$(current_account_hash);
  printf "%s" "{\"session_id\":\"s1\"}" | bash "$PRODUCER" || exit 1;
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-B\"}}" > "$HOME/.claude.json";
  new=$(current_account_hash);
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{},\"seven_day\":{\"utilization\":4,\"resets_at\":\"R7\"}}" "JSON" > "$stub";
  printf "%s" "{\"session_id\":\"s1\"}" | USAGE_FORCE_REFRESH=1 bash "$PRODUCER" || exit 1;
  jq -e --arg a "$new" ".account == \$a and .five_hour == {} and .seven_day.utilization == 4" "$CLAUDE_USAGE_CACHE" || exit 1;
  printf "%s" "{\"session_id\":\"s1\",\"rate_limits\":{\"seven_day\":{\"utilization\":50}}}" | USAGE_FORCE_REFRESH=1 bash "$PRODUCER" 2>/dev/null || exit 1;
  [ "$(jq -r .account "$CLAUDE_USAGE_CACHE")" = "$old" ] || exit 1;
  rm -f "$HOME/.claude.json";
  printf "%s" "{\"session_id\":\"s1\"}" | USAGE_FORCE_REFRESH=1 bash "$PRODUCER" 2>/dev/null || exit 1;
  [ "$(jq -r .account "$CLAUDE_USAGE_CACHE")" = "$old" ] || exit 1;
  [ "$new" != "$old" ] || exit 1;
'

run_test "(19) item 4: USAGE_FORCE_REFRESH=1 bypasses the rates-path TTL and stamps a fresh derived_at" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-19.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD;
  seed="{\"five_hour\":{\"utilization\":1,\"resets_at\":\"X\"},\"seven_day\":{\"utilization\":1,\"resets_at\":\"Y\"},\"extra_usage\":{},\"derived_at\":1}";
  printf "%s" "$seed" > "$CLAUDE_USAGE_CACHE";
  export USAGE_FORCE_REFRESH=1;
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":63.4,\"resets_at\":\"Z\"}}}" | bash "$PRODUCER";
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "63.4" ] || exit 1;
  [ "$(jq -r ".derived_at" "$CLAUDE_USAGE_CACHE")" != "1" ] || exit 1;
'

run_test "(20) item 4: USAGE_FORCE_REFRESH=1 bypasses the OAuth TTL (stub invoked despite fresh oauth_checked_at)" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-20.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  now=$(date +%s);
  printf "%s" "{\"five_hour\":{\"utilization\":40,\"resets_at\":\"R5\"},\"seven_day\":{\"utilization\":8,\"resets_at\":\"R7\"},\"extra_usage\":{\"is_enabled\":true},\"oauth_checked_at\":$now}" > "$CLAUDE_USAGE_CACHE";
  stub="$W/stub.sh"; export OAUTH_MARKER="$W/marker";
  printf "%s\n" "#!/usr/bin/env bash" ": > \"\$OAUTH_MARKER\"" "echo {}" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  export USAGE_FORCE_REFRESH=1;
  printf "%s" "{\"model\":{}}" | bash "$PRODUCER";
  [ -e "$OAUTH_MARKER" ] || exit 1;
'

run_test "(21) item 5: a cross-account overwrite (rates path) emits a stderr WARN naming both account hashes, and still overwrites" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-21.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-A\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD; export USAGE_CACHE_TTL=0;
  printf "%s" "{\"session_id\":\"sess-A\",\"rate_limits\":{\"five_hour\":{\"utilization\":10,\"resets_at\":\"R\"}}}" | bash "$PRODUCER" >/dev/null 2>"$W/err1.log";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-B\"}}" > "$HOME/.claude.json";
  printf "%s" "{\"session_id\":\"sess-B\",\"rate_limits\":{\"five_hour\":{\"utilization\":11,\"resets_at\":\"R\"}}}" | bash "$PRODUCER" >/dev/null 2>"$W/err2.log";
  grep -qi "different account" "$W/err2.log" || exit 1;
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "11" ] || exit 1;
'

run_test "(22) a session-less OAuth write stamps the CURRENT identity hash and names its caller in produced_by (caller:pid)" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-22.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-A\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  . "$STATUSLINE_DIR/../lib/usage-cache-identity.sh"; want=$(current_account_hash); [ -n "$want" ] || exit 1;
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub"; export USAGE_OAUTH_TTL=0;
  export USAGE_PRODUCER_CALLER="bank-preflight/worker-x";
  bash "$PRODUCER" </dev/null;
  [ "$(jq -r ".account" "$CLAUDE_USAGE_CACHE")" = "$want" ] || exit 1;
  [[ "$(jq -r ".produced_by" "$CLAUDE_USAGE_CACHE")" =~ ^bank-preflight/worker-x:[0-9]+$ ]] || exit 1;
'

run_test "(23) an unnamed caller is stamped unknown:pid; a caller name with shell/JSON-hostile bytes is sanitized" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-23.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD USAGE_PRODUCER_CALLER;
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":63.4,\"resets_at\":\"Z\"}}}" | bash "$PRODUCER";
  [[ "$(jq -r ".produced_by" "$CLAUDE_USAGE_CACHE")" =~ ^unknown:[0-9]+$ ]] || exit 1;
  export USAGE_CACHE_TTL=0; export USAGE_PRODUCER_CALLER="a b\"\$(x);c";
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":64,\"resets_at\":\"Z\"}}}" | bash "$PRODUCER";
  [[ "$(jq -r ".produced_by" "$CLAUDE_USAGE_CACHE")" =~ ^a_b___x__c:[0-9]+$ ]] || exit 1;
'

run_test "(24) a real account switch STILL reads as a mismatch, an unchanged account never does (the account-identity guard is not weakened)" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-24.XXXXXX"); export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-A\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  . "$STATUSLINE_DIR/../lib/usage-cache-identity.sh";
  unset USAGE_OAUTH_CMD;
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":10,\"resets_at\":\"Z\"}}}" | bash "$PRODUCER";
  usage_cache_account_mismatch "$CLAUDE_USAGE_CACHE" && exit 1;
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-account-B\"}}" > "$HOME/.claude.json";
  usage_cache_account_mismatch "$CLAUDE_USAGE_CACHE" || exit 1;
'

run_test "(11a) oauth: API-empty five_hour + numeric seven_day stamps, and drops the stale carried five_hour" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-11a.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  for empty in "{\"utilization\":null,\"resets_at\":\"R\"}" "{}" "null"; do
    printf "%s" "{\"five_hour\":{\"utilization\":90,\"resets_at\":\"old\"},\"seven_day\":{\"utilization\":8},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
    stub="$W/stub.sh";
    printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":$empty,\"seven_day\":{\"utilization\":43,\"resets_at\":\"R7\"}}" "JSON" > "$stub";
    chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
    before=$(date +%s); bash "$PRODUCER" </dev/null || exit 1;
    stamp=$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE");
    [ "$stamp" -ge "$before" ] && [ "$stamp" -le "$(date +%s)" ] || exit 1;
    jq -e ".five_hour == {} and .seven_day.utilization == 43" "$CLAUDE_USAGE_CACHE" || exit 1;
  done;
'

run_test "(11b) stdin: rate_limits with an empty five_hour + numeric seven_day stamps, and drops the stale carried five_hour" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-11b.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD; export USAGE_CACHE_TTL=0;
  for empty in "null" "{}"; do
    printf "%s" "{\"five_hour\":{\"utilization\":90},\"seven_day\":{\"utilization\":8},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
    before=$(date +%s);
    printf "%s" "{\"rate_limits\":{\"five_hour\":$empty,\"seven_day\":{\"utilization\":43}}}" | bash "$PRODUCER" || exit 1;
    stamp=$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE");
    [ "$stamp" -ge "$before" ] && [ "$stamp" -le "$(date +%s)" ] || exit 1;
    jq -e ".five_hour == {} and .seven_day.utilization == 43" "$CLAUDE_USAGE_CACHE" || exit 1;
  done;
'

run_test "(11c) control: a malformed oauth five_hour or a missing or malformed seven_day keeps the prior stamp" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-11c.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  stub="$W/stub.sh"; : > "$stub"; chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
  for payload in \
    "{\"five_hour\":{\"utilization\":\"x\"},\"seven_day\":{\"utilization\":43}}" \
    "{\"five_hour\":{\"utilization\":-1},\"seven_day\":{\"utilization\":43}}" \
    "{\"five_hour\":{\"utilization\":101},\"seven_day\":{\"utilization\":43}}" \
    "{\"five_hour\":{\"utilization\":false},\"seven_day\":{\"utilization\":43}}" \
    "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":\"x\"}}" \
    "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":150}}" \
    "{\"five_hour\":{\"utilization\":null},\"seven_day\":{\"utilization\":null}}" \
    "{\"five_hour\":{\"used_percentage\":95},\"seven_day\":{\"utilization\":43}}" \
    "{\"five_hour\":null,\"seven_day\":{\"utilization\":150}}" \
    "{\"five_hour\":null,\"seven_day\":{\"utilization\":-1}}" \
    "{\"five_hour\":null,\"seven_day\":{\"utilization\":\"x\"}}" \
    "{\"five_hour\":{\"utilization\":10}}"; do
    printf "%s" "{\"five_hour\":{\"utilization\":40},\"seven_day\":{\"utilization\":8},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
    printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "$payload" "JSON" > "$stub";
    bash "$PRODUCER" </dev/null || exit 1;
    jq -e ".derived_at != null" "$CLAUDE_USAGE_CACHE" >/dev/null || { echo "no cache written for: $payload" >&2; exit 1; };
    [ "$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE")" = "1234567890" ] || { echo "stamped on: $payload" >&2; exit 1; };
  done;
'

run_test "(11d) control: stdin windows out of range or without a valid seven_day keep the prior stamp; both numeric still stamp" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-11d.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD; export USAGE_CACHE_TTL=0;
  for rl in \
    "{\"five_hour\":{\"utilization\":101},\"seven_day\":{\"utilization\":43}}" \
    "{\"five_hour\":{\"utilization\":-5},\"seven_day\":{\"utilization\":43}}" \
    "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":101}}" \
    "{\"five_hour\":{\"utilization\":10}}" \
    "{\"five_hour\":{\"utilization\":false},\"seven_day\":{\"utilization\":43}}" \
    "{\"five_hour\":\"x\",\"seven_day\":{\"utilization\":43}}" \
    "{\"five_hour\":null,\"seven_day\":{\"utilization\":150}}" \
    "{\"five_hour\":null,\"seven_day\":{\"utilization\":-1}}" \
    "{\"five_hour\":null,\"seven_day\":{\"utilization\":\"x\"}}" \
    "{\"five_hour\":{\"utilization\":10},\"seven_day\":null}" \
    "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":\"x\"}}" \
    "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":-1}}" \
    "{\"five_hour\":{\"utilization\":\"10\"},\"seven_day\":{\"utilization\":43}}" \
    "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":\"43\"}}" \
    "{\"five_hour\":null,\"seven_day\":{\"utilization\":\"43\"}}" \
    "{\"five_hour\":{\"used_percentage\":false},\"seven_day\":{\"utilization\":43}}"; do
    printf "%s" "{\"five_hour\":{\"utilization\":40},\"seven_day\":{\"utilization\":8},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
    printf "%s" "{\"rate_limits\":$rl}" | bash "$PRODUCER" || exit 1;
    jq -e ".derived_at != null" "$CLAUDE_USAGE_CACHE" >/dev/null || { echo "no cache written for: $rl" >&2; exit 1; };
    [ "$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE")" = "1234567890" ] || { echo "stamped on: $rl" >&2; exit 1; };
  done;
  printf "%s" "{\"five_hour\":{\"utilization\":40},\"seven_day\":{\"utilization\":8},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":0},\"seven_day\":{\"utilization\":100}}}" | bash "$PRODUCER" || exit 1;
  [ "$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE")" -gt 1234567890 ] || exit 1;
'

run_test "(11e) a fetch with an empty five_hour and numeric seven_day gives a bank verdict other than BANK-STALE" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-11e.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-11e\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  stub="$W/stub.sh";
  noflt="$W/no-fleet-ps.sh"; printf "%s\n" "#!/usr/bin/env bash" "true" > "$noflt"; chmod +x "$noflt";
  for cs in "43 PROCEED" "100 SKIPPED-BANK"; do
    set -- $cs;
    rm -f "$CLAUDE_USAGE_CACHE";
    printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":null,\"resets_at\":null},\"seven_day\":{\"utilization\":$1,\"resets_at\":\"R7\"}}" "JSON" > "$stub";
    chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
    bash "$PRODUCER" </dev/null || exit 1;
    v=$(CADENCE_USAGE_CACHE="$CLAUDE_USAGE_CACHE" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" \
        CADENCE_USAGE_WORKER=test8827 FLEET_PS_CMD="$noflt" bash "$STATUSLINE_DIR/../lib/usage-preflight.sh" </dev/null 2>/dev/null | tail -n1);
    [ "$v" = "$2" ] || { echo "seven_day $1: verdict $v, wanted $2" >&2; exit 1; };
  done;
  export USAGE_CACHE_TTL=0; unset USAGE_OAUTH_CMD;
  . "$STATUSLINE_DIR/../lib/usage-cache-identity.sh"; want=$(current_account_hash); [ -n "$want" ] || exit 1;
  for c in "10 100 10 \"100\"" "100 10 \"100\" 10"; do
    set -- $c;
    printf "%s" "{\"five_hour\":{\"utilization\":$1},\"seven_day\":{\"utilization\":$2},\"account\":\"$want\",\"primaries_refreshed_at\":$(date +%s)}" > "$CLAUDE_USAGE_CACHE";
    printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":$3},\"seven_day\":{\"utilization\":$4}}}" | bash "$PRODUCER" || exit 1;
    v=$(CADENCE_USAGE_CACHE="$CLAUDE_USAGE_CACHE" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" \
        CADENCE_USAGE_WORKER=test8827 FLEET_PS_CMD="$noflt" bash "$STATUSLINE_DIR/../lib/usage-preflight.sh" </dev/null 2>/dev/null | tail -n1);
    [ "$v" = "SKIPPED-BANK" ] || { echo "stdin five_hour $3 seven_day $4 over a fresh stamp ($1/$2): verdict $v, wanted SKIPPED-BANK" >&2; exit 1; };
  done;
'

run_test "(11g) the real stdin shape, used_percentage, stamps fresh and mirrors the numbers" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-11g.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD; export USAGE_CACHE_TTL=0;
  for c in \
    "{\"five_hour\":{\"used_percentage\":42,\"resets_at\":1783339200},\"seven_day\":{\"used_percentage\":68,\"resets_at\":1783900800}}|42|68" \
    "{\"five_hour\":{\"used_percentage\":95},\"seven_day\":{\"utilization\":43}}|95|43" \
    "{\"five_hour\":null,\"seven_day\":{\"used_percentage\":43}}|null|43"; do
    rl=${c%%|*}; rest=${c#*|}; fh=${rest%%|*}; sd=${rest#*|};
    printf "%s" "{\"five_hour\":{\"utilization\":40},\"seven_day\":{\"utilization\":8},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
    printf "%s" "{\"rate_limits\":$rl}" | bash "$PRODUCER" || exit 1;
    [ "$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE")" -gt 1234567890 ] || { echo "no fresh stamp for: $rl" >&2; exit 1; };
    [ "$(jq -r ".seven_day.utilization" "$CLAUDE_USAGE_CACHE")" = "$sd" ] || { echo "seven_day not mirrored for: $rl" >&2; exit 1; };
    [ "$(jq -r ".five_hour.utilization // \"null\"" "$CLAUDE_USAGE_CACHE")" = "$fh" ] || { echo "five_hour not mirrored for: $rl" >&2; exit 1; };
  done;
  printf "%s" "{\"five_hour\":{\"utilization\":40},\"seven_day\":{\"utilization\":8},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"used_percentage\":42,\"resets_at\":1783339200},\"seven_day\":{\"used_percentage\":68,\"resets_at\":1783900800}}}" | bash "$PRODUCER" || exit 1;
  [ "$(jq -r ".five_hour.resets_at" "$CLAUDE_USAGE_CACHE")" = "1783339200" ] || exit 1;
  [ "$(jq -r ".seven_day.resets_at" "$CLAUDE_USAGE_CACHE")" = "1783900800" ] || exit 1;
'

run_test "(11h) an oauth fetch with a non-number window carries the cached window and the prior stamp" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-11h.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-11h\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  . "$STATUSLINE_DIR/../lib/usage-cache-identity.sh"; want=$(current_account_hash); [ -n "$want" ] || exit 1;
  stub="$W/stub.sh"; export USAGE_OAUTH_CMD="$stub"; export USAGE_OAUTH_TTL=0;
  noflt="$W/no-fleet-ps.sh"; printf "%s\n" "#!/usr/bin/env bash" "true" > "$noflt"; chmod +x "$noflt";
  for c in "five_hour \"10\"" "five_hour false" "seven_day \"10\"" "seven_day false"; do
    set -- $c; w=$1; bad=$2;
    if [ "$w" = five_hour ]; then f=$bad; s=10; else f=10; s=$bad; fi;
    printf "%s" "{\"five_hour\":{\"utilization\":100},\"seven_day\":{\"utilization\":100},\"account\":\"$want\",\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
    printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":$f},\"seven_day\":{\"utilization\":$s}}" "JSON" > "$stub"; chmod +x "$stub";
    bash "$PRODUCER" </dev/null || exit 1;
    [ "$(jq -r ".$w.utilization" "$CLAUDE_USAGE_CACHE")" = "100" ] || { echo "oauth $w $bad: the cached high $w was not carried" >&2; exit 1; };
    [ "$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE")" = "1234567890" ] || { echo "oauth $w $bad: stamped" >&2; exit 1; };
  done;
  printf "%s" "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":100},\"account\":\"$want\",\"primaries_refreshed_at\":$(date +%s)}" > "$CLAUDE_USAGE_CACHE";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":\"10\"}}" "JSON" > "$stub"; chmod +x "$stub";
  bash "$PRODUCER" </dev/null || exit 1;
  v=$(CADENCE_USAGE_CACHE="$CLAUDE_USAGE_CACHE" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" \
      CADENCE_USAGE_WORKER=test8827 FLEET_PS_CMD="$noflt" bash "$STATUSLINE_DIR/../lib/usage-preflight.sh" </dev/null 2>/dev/null | tail -n1);
  [ "$v" = "SKIPPED-BANK" ] || { echo "oauth seven_day string over a fresh stamp: verdict $v, wanted SKIPPED-BANK" >&2; exit 1; };
'

run_test "(11f) fully spent or fully free windows stamp fresh on both branches (0 and 100 are valid)" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-11f.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  stub="$W/stub.sh"; : > "$stub"; chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub"; export USAGE_CACHE_TTL=0;
  for cs in "0 0" "null 100" "0 100" "100 0"; do
    set -- $cs;
    for branch in oauth stdin; do
      printf "%s" "{\"five_hour\":{\"utilization\":40},\"seven_day\":{\"utilization\":8},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
      before=$(date +%s);
      if [ "$branch" = oauth ]; then
        printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":$1},\"seven_day\":{\"utilization\":$2}}" "JSON" > "$stub";
        bash "$PRODUCER" </dev/null || exit 1;
      else
        printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":$1},\"seven_day\":{\"utilization\":$2}}}" | bash "$PRODUCER" || exit 1;
      fi;
      stamp=$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE");
      { [ "$stamp" -ge "$before" ] && [ "$stamp" -le "$(date +%s)" ]; } || { echo "$branch five_hour=$1 seven_day=$2: stamp $stamp" >&2; exit 1; };
    done;
  done;
'

run_test "(25a) stdin: a valid seven_day with the five_hour key ABSENT stamps now and writes five_hour {}" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-25a.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  unset USAGE_OAUTH_CMD; export USAGE_CACHE_TTL=0;
  for rl in "{\"seven_day\":{\"utilization\":24,\"resets_at\":\"R7\"}}" "{\"seven_day\":{\"used_percentage\":24}}"; do
    printf "%s" "{\"five_hour\":{\"utilization\":90,\"resets_at\":\"old\"},\"seven_day\":{\"utilization\":8},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
    before=$(date +%s);
    printf "%s" "{\"rate_limits\":$rl}" | bash "$PRODUCER" || exit 1;
    stamp=$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE");
    { [ "$stamp" -ge "$before" ] && [ "$stamp" -le "$(date +%s)" ]; } || { echo "stdin $rl: stamp $stamp, wanted now" >&2; exit 1; };
    jq -e ".five_hour == {} and .seven_day.utilization == 24" "$CLAUDE_USAGE_CACHE" >/dev/null || { echo "stdin $rl: five_hour not {} or seven_day not 24" >&2; exit 1; };
  done;
'

run_test "(25b) oauth: a stale oauth_checked_at, no stdin, valid seven_day and an absent or empty five_hour stamps now; a throttled run leaves the stamp" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-25b.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  stub="$W/stub.sh"; export USAGE_OAUTH_CMD="$stub"; export OAUTH_MARKER="$W/marker";
  unset USAGE_OAUTH_TTL;
  for body in "{\"seven_day\":{\"utilization\":24}}" "{\"five_hour\":{},\"seven_day\":{\"utilization\":24}}"; do
    printf "%s" "{\"five_hour\":{\"utilization\":90},\"seven_day\":{\"utilization\":8},\"oauth_checked_at\":1234567890,\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
    printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "$body" "JSON" > "$stub"; chmod +x "$stub";
    before=$(date +%s);
    bash "$PRODUCER" </dev/null || exit 1;
    stamp=$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE");
    { [ "$stamp" -ge "$before" ] && [ "$stamp" -le "$(date +%s)" ]; } || { echo "oauth $body: stamp $stamp, wanted now" >&2; exit 1; };
    jq -e ".five_hour == {} and .seven_day.utilization == 24" "$CLAUDE_USAGE_CACHE" >/dev/null || { echo "oauth $body: five_hour not {} or seven_day not 24" >&2; exit 1; };
  done;
  now=$(date +%s);
  printf "%s" "{\"five_hour\":{\"utilization\":90},\"seven_day\":{\"utilization\":8},\"oauth_checked_at\":$now,\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
  printf "%s\n" "#!/usr/bin/env bash" ": > \"\$OAUTH_MARKER\"" "cat <<JSON" "{\"seven_day\":{\"utilization\":24}}" "JSON" > "$stub"; chmod +x "$stub";
  rm -f "$OAUTH_MARKER"; bash "$PRODUCER" </dev/null || exit 1;
  [ ! -e "$OAUTH_MARKER" ] || { echo "throttled run invoked the stub" >&2; exit 1; };
  [ "$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE")" = "1234567890" ] || { echo "throttled run moved the stamp" >&2; exit 1; };
'

run_test "(25c) control: a malformed seven_day with the five_hour key absent keeps the prior stamp, and the preflight reads BANK-STALE" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-25c.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-25c\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  . "$STATUSLINE_DIR/../lib/usage-cache-identity.sh"; want=$(current_account_hash); [ -n "$want" ] || exit 1;
  stub="$W/stub.sh"; export USAGE_CACHE_TTL=0; export USAGE_OAUTH_TTL=0;
  noflt="$W/no-fleet-ps.sh"; printf "%s\n" "#!/usr/bin/env bash" "true" > "$noflt"; chmod +x "$noflt";
  for sd in "\"x\"" "150" "\"24\""; do
    for branch in stdin oauth; do
      printf "%s" "{\"five_hour\":{\"utilization\":40},\"seven_day\":{\"utilization\":8},\"account\":\"$want\",\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
      if [ "$branch" = stdin ]; then
        unset USAGE_OAUTH_CMD;
        printf "%s" "{\"rate_limits\":{\"seven_day\":{\"utilization\":$sd}}}" | bash "$PRODUCER" || exit 1;
      else
        printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"seven_day\":{\"utilization\":$sd}}" "JSON" > "$stub"; chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
        bash "$PRODUCER" </dev/null || exit 1;
      fi;
      jq -e ".derived_at != null" "$CLAUDE_USAGE_CACHE" >/dev/null || { echo "$branch seven_day $sd: no cache written" >&2; exit 1; };
      [ "$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE")" = "1234567890" ] || { echo "$branch seven_day $sd: stamped" >&2; exit 1; };
      v=$(CADENCE_USAGE_CACHE="$CLAUDE_USAGE_CACHE" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" \
          CADENCE_USAGE_WORKER=test9821 FLEET_PS_CMD="$noflt" bash "$STATUSLINE_DIR/../lib/usage-preflight.sh" </dev/null 2>/dev/null | tail -n1);
      [ "$v" = "BANK-STALE" ] || { echo "$branch seven_day $sd: verdict $v, wanted BANK-STALE" >&2; exit 1; };
    done;
  done;
'

run_test "(25d) control: a PRESENT malformed five_hour with a valid seven_day keeps the prior stamp on both branches" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-25d.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  stub="$W/stub.sh"; export USAGE_CACHE_TTL=0; export USAGE_OAUTH_TTL=0;
  for fh in "\"x\"" "false" "{\"utilization\":\"x\"}" "{\"utilization\":101}" "{\"utilization\":-1}" "{\"utilization\":\"10\"}"; do
    for branch in stdin oauth; do
      printf "%s" "{\"five_hour\":{\"utilization\":40},\"seven_day\":{\"utilization\":8},\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
      if [ "$branch" = stdin ]; then
        unset USAGE_OAUTH_CMD;
        printf "%s" "{\"rate_limits\":{\"five_hour\":$fh,\"seven_day\":{\"utilization\":24}}}" | bash "$PRODUCER" || exit 1;
      else
        printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":$fh,\"seven_day\":{\"utilization\":24}}" "JSON" > "$stub"; chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
        bash "$PRODUCER" </dev/null || exit 1;
      fi;
      [ "$(jq -r ".primaries_refreshed_at" "$CLAUDE_USAGE_CACHE")" = "1234567890" ] || { echo "$branch five_hour $fh: stamped" >&2; exit 1; };
    done;
  done;
'

run_test "(25e) proof: a seven_day of 24 with no five_hour, through either branch, gives PROCEED (not BANK-STALE) from the preflight" '
  W=$(mktemp -d "${TMPDIR:-/tmp}/usage-cache-producer-25e.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  printf "%s" "{\"oauthAccount\":{\"accountUuid\":\"uuid-25e\"}}" > "$HOME/.claude.json";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json";
  . "$STATUSLINE_DIR/../lib/usage-cache-identity.sh"; want=$(current_account_hash); [ -n "$want" ] || exit 1;
  stub="$W/stub.sh"; export USAGE_CACHE_TTL=0; export USAGE_OAUTH_TTL=0;
  noflt="$W/no-fleet-ps.sh"; printf "%s\n" "#!/usr/bin/env bash" "true" > "$noflt"; chmod +x "$noflt";
  for branch in stdin oauth; do
    printf "%s" "{\"five_hour\":{},\"seven_day\":{\"utilization\":24},\"account\":\"$want\",\"primaries_refreshed_at\":1234567890}" > "$CLAUDE_USAGE_CACHE";
    if [ "$branch" = stdin ]; then
      unset USAGE_OAUTH_CMD;
      printf "%s" "{\"rate_limits\":{\"seven_day\":{\"utilization\":24}}}" | bash "$PRODUCER" || exit 1;
    else
      printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"seven_day\":{\"utilization\":24}}" "JSON" > "$stub"; chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub";
      bash "$PRODUCER" </dev/null || exit 1;
    fi;
    v=$(CADENCE_USAGE_CACHE="$CLAUDE_USAGE_CACHE" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" \
        CADENCE_USAGE_WORKER=test9821 FLEET_PS_CMD="$noflt" bash "$STATUSLINE_DIR/../lib/usage-preflight.sh" </dev/null 2>/dev/null | tail -n1);
    [ "$v" = "PROCEED" ] || { echo "$branch: verdict $v, wanted PROCEED" >&2; exit 1; };
  done;
'

run_test "(26a) USAGE_PRODUCER_KEYS_OUT holds key paths only, no value and no token string" '
  W=$(mktemp -d "$TMPDIR/usage-cache-producer-26.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json"; export USAGE_FORCE_REFRESH=1;
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":11,\"resets_at\":\"VALUE-RESET-5H\"},\"seven_day\":{\"utilization\":22,\"resets_at\":\"VALUE-RESET-7D\"},\"seven_day_fable\":null,\"extra_usage\":{\"is_enabled\":true,\"used_credits\":987654}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub"; export CLAUDE_CODE_OAUTH_TOKEN="TOKEN-SECRET-26a";
  export USAGE_PRODUCER_KEYS_OUT="$W/keys.json";
  printf "{}" | bash "$PRODUCER" || exit 1;
  [ -f "$USAGE_PRODUCER_KEYS_OUT" ] || { echo "no keys file" >&2; exit 1; };
  for p in five_hour.utilization five_hour.resets_at seven_day.utilization seven_day.resets_at seven_day_fable extra_usage.is_enabled extra_usage.used_credits; do
    jq -e --arg p "$p" "index(\$p) != null" "$USAGE_PRODUCER_KEYS_OUT" >/dev/null || { echo "missing path $p" >&2; exit 1; };
  done;
  [ "$(jq -r "length" "$USAGE_PRODUCER_KEYS_OUT")" = "7" ] || { echo "unexpected path count" >&2; exit 1; };
  export USAGE_PRODUCER_KEYS_OUT="$W/keys-stdin.json"; export CLAUDE_USAGE_CACHE="$W/cache2.json";
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":7777,\"resets_at\":\"VALUE-STDIN\"}}}" | bash "$PRODUCER" || exit 1;
  [ "$(jq -c "." "$USAGE_PRODUCER_KEYS_OUT")" = "[\"rate_limits.five_hour.utilization\",\"rate_limits.five_hour.resets_at\"]" ] || { echo "stdin paths wrong" >&2; exit 1; };
  for v in VALUE- TOKEN-SECRET 987654 7777; do
    grep -q "$v" "$W/keys.json" "$W/keys-stdin.json" && { echo "value leaked: $v" >&2; exit 1; };
  done;
  exit 0;
'

run_test "(26b) with the seam unset no keys file is written and the cache bytes equal the seam-set run" '
  W=$(mktemp -d "$TMPDIR/usage-cache-producer-26.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export HUD_USAGE_SNAPSHOT="$W/hud.json"; export USAGE_FORCE_REFRESH=1;
  stub="$W/stub.sh";
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"five_hour\":{\"utilization\":11,\"resets_at\":\"R5\"},\"seven_day\":{\"utilization\":22,\"resets_at\":\"R7\"},\"extra_usage\":{\"used_credits\":5}}" "JSON" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub"; seed="{\"five_hour\":{\"utilization\":1},\"seven_day\":{\"utilization\":2},\"extra_usage\":{}}";
  norm="del(.derived_at, .oauth_checked_at, .primaries_refreshed_at, .produced_by)";
  export CLAUDE_USAGE_CACHE="$W/unset.json"; printf "%s" "$seed" > "$CLAUDE_USAGE_CACHE";
  unset USAGE_PRODUCER_KEYS_OUT; printf "{}" | bash "$PRODUCER" || exit 1;
  [ ! -e "$W/keys.json" ] || exit 1;
  export CLAUDE_USAGE_CACHE="$W/set.json"; printf "%s" "$seed" > "$CLAUDE_USAGE_CACHE";
  export USAGE_PRODUCER_KEYS_OUT="$W/keys.json"; printf "{}" | bash "$PRODUCER" || exit 1;
  [ -f "$W/keys.json" ] || { echo "seam set wrote no keys file" >&2; exit 1; };
  [ "$(jq -S "$norm" "$W/unset.json")" = "$(jq -S "$norm" "$W/set.json")" ] || { echo "cache differs with the seam set" >&2; exit 1; };
  exit 0;
'

FAKE_CLAUDE="$SUITE_TMP/fake-claude.mjs"
cat > "$FAKE_CLAUDE" <<'FAKE_EOF'
#!/usr/bin/env node
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const mode = process.env.FAKE_MODE || "ok";
const log = (line) => process.env.FAKE_LOG && appendFileSync(process.env.FAKE_LOG, line + "\n");
log("argv " + process.argv.slice(2).join(" "));
if (mode === "crash") process.exit(1);
const reply = (id, response, subtype = "success") =>
  process.stdout.write(JSON.stringify({ type: "control_response", response: { subtype, request_id: id, response } }) + "\n");
const rateLimits = {
  five_hour: { utilization: 31, resets_at: "R5" },
  seven_day: { utilization: 12, resets_at: "R7" },
  model_scoped: [{ display_name: "Fable", utilization: 9, resets_at: "R7" }, { nope: 1 }],
  extra_usage: { is_enabled: true, used_credits: 5, monthly_limit: 100, utilization: 5 },
  spend: { enabled: true, used: { amount_minor: 1, currency: "USD", exponent: 2 }, limit: { amount_minor: 100, currency: "USD", exponent: 2 } },
};
createInterface({ input: process.stdin }).on("line", (line) => {
  const m = JSON.parse(line);
  log("msg " + m.type + " " + JSON.stringify(m.request || {}));
  if (m.type !== "control_request" || mode === "silent") return;
  if (m.request.subtype === "initialize") return reply(m.request_id, { commands: [], account: {} });
  if (m.request.subtype !== "get_usage") return;
  if (mode === "refuse") return reply(m.request_id, "boom", "error");
  if (mode === "unavailable") return reply(m.request_id, { rate_limits_available: false, rate_limits: null });
  if (mode === "null") return reply(m.request_id, { rate_limits_available: true, rate_limits: null });
  if (mode === "garbage-then-ok") process.stdout.write("not json\n");
  if (mode === "malformed") return reply(m.request_id, { rate_limits_available: true, rate_limits: Object.assign({}, rateLimits, { five_hour: { utilization: "87", resets_at: "R5" } }) });
  if (mode === "malformed-only") return reply(m.request_id, { rate_limits_available: true, rate_limits: { five_hour: { utilization: "87", resets_at: "R5" } } });
  const seven = process.env.FAKE_SEVEN ? { seven_day: JSON.parse(process.env.FAKE_SEVEN) } : {};
  reply(m.request_id, { rate_limits_available: true, rate_limits: Object.assign({}, rateLimits, seven) });
});
setInterval(() => {}, 1000);
FAKE_EOF
chmod +x "$FAKE_CLAUDE"
export FAKE_CLAUDE

run_test "(27) default path probes claude over stdio: cache gains model_scoped, no curl, no credentials read, no user message" '
  W=$(mktemp -d "$TMPDIR/usage-cache-producer.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME/.claude" "$W/bin";
  printf "%s" "{\"claudeAiOauth\":{\"accessToken\":\"SECRET-TOKEN\"}}" > "$HOME/.claude/.credentials.json";
  printf "%s\n" "#!/usr/bin/env bash" "echo curl >> \"$W/curl.log\"" "exit 22" > "$W/bin/curl"; chmod +x "$W/bin/curl";
  export PATH="$W/bin:$PATH" CLAUDE_USAGE_PROBE_BIN="$FAKE_CLAUDE" FAKE_MODE=ok FAKE_LOG="$W/fake.log";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json"; export USAGE_PRODUCER_KEYS_OUT="$W/keys.json";
  unset USAGE_OAUTH_CMD CLAUDE_CODE_OAUTH_TOKEN;
  printf "{}" | bash "$PRODUCER" || exit 1;
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "31" ] || exit 1;
  [ "$(jq -r ".five_hour.resets_at" "$CLAUDE_USAGE_CACHE")" = "R5" ] || exit 1;
  [ "$(jq -r ".model_scoped|length" "$CLAUDE_USAGE_CACHE")" = "1" ] || exit 1;
  [ "$(jq -r ".model_scoped[0].display_name" "$CLAUDE_USAGE_CACHE")" = "Fable" ] || exit 1;
  [ "$(jq -r ".extra_usage.used_credits" "$CLAUDE_USAGE_CACHE")" = "5" ] || exit 1;
  [ "$(jq -r ".five_hour.used_percentage" "$HUD_USAGE_SNAPSHOT")" = "31" ] || exit 1;
  jq -e "index(\"model_scoped.0.display_name\") != null and index(\"model_scoped.0.utilization\") != null" "$USAGE_PRODUCER_KEYS_OUT" >/dev/null || exit 1;
  [ ! -e "$W/curl.log" ] || exit 1;
  grep -q "SECRET-TOKEN" "$CLAUDE_USAGE_CACHE" "$HUD_USAGE_SNAPSHOT" "$USAGE_PRODUCER_KEYS_OUT" && exit 1;
  [ "$(grep -c "^msg " "$FAKE_LOG")" = "2" ] || exit 1;
  grep -q "^msg control_request {\"subtype\":\"initialize\"}" "$FAKE_LOG" || exit 1;
  grep -q "\"subtype\":\"get_usage\",\"skip_behaviors\":true" "$FAKE_LOG" || exit 1;
  grep -q -- "--input-format stream-json" "$FAKE_LOG" || exit 1;
  exit 0;
'

run_test "(28) every probe failure mode -> exit 0, WARN, cache byte-identical, backoff marker written" '
  for mode in unavailable null refuse crash silent missing malformed-only; do
    W=$(mktemp -d "$TMPDIR/usage-cache-producer.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
    export CLAUDE_USAGE_PROBE_BIN="$FAKE_CLAUDE" FAKE_MODE="$mode" CLAUDE_USAGE_PROBE_TIMEOUT_MS=700 FAKE_LOG="$W/fake.log";
    [ "$mode" = "missing" ] && export CLAUDE_USAGE_PROBE_BIN="$W/no-such-claude";
    export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json"; unset USAGE_OAUTH_CMD;
    printf "%s" "{\"five_hour\":{\"utilization\":5},\"seven_day\":{\"utilization\":6},\"extra_usage\":{}}" > "$CLAUDE_USAGE_CACHE";
    before=$(cat "$CLAUDE_USAGE_CACHE");
    printf "{}" | bash "$PRODUCER" 2>"$W/err" || { echo "rc!=0 for $mode" >&2; exit 1; };
    [ "$(cat "$CLAUDE_USAGE_CACHE")" = "$before" ] || { echo "cache changed for $mode" >&2; exit 1; };
    grep -q "WARN usage-cache-producer: usage fetch failed" "$W/err" || { echo "no WARN for $mode" >&2; exit 1; };
    [ -e "$CLAUDE_USAGE_CACHE.probe-failed" ] || { echo "no backoff marker for $mode" >&2; exit 1; };
    [ ! -e "$HUD_USAGE_SNAPSHOT" ] || exit 1;
  done;
  sleep 1; pgrep -f "$FAKE_CLAUDE" >/dev/null && { echo "fake claude outlived the timeout" >&2; exit 1; };
  exit 0;
'

run_test "(28b) backoff skips the probe, FORCE_REFRESH bypasses it, a success clears the marker" '
  W=$(mktemp -d "$TMPDIR/usage-cache-producer.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_PROBE_BIN="$FAKE_CLAUDE" FAKE_MODE=null FAKE_LOG="$W/fake.log";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json"; unset USAGE_OAUTH_CMD;
  printf "%s" "{\"five_hour\":{\"utilization\":5},\"seven_day\":{\"utilization\":6},\"extra_usage\":{}}" > "$CLAUDE_USAGE_CACHE";
  before=$(cat "$CLAUDE_USAGE_CACHE");
  printf "{}" | bash "$PRODUCER" 2>/dev/null || exit 1;
  [ "$(grep -c "^argv " "$FAKE_LOG")" = "1" ] || exit 1;
  printf "{}" | bash "$PRODUCER" 2>"$W/err2" || exit 1;
  [ "$(grep -c "^argv " "$FAKE_LOG")" = "1" ] || exit 1;
  grep -q "backing off" "$W/err2" || exit 1;
  [ "$(cat "$CLAUDE_USAGE_CACHE")" = "$before" ] || exit 1;
  USAGE_FORCE_REFRESH=1 bash "$PRODUCER" </dev/null 2>/dev/null || exit 1;
  [ "$(grep -c "^argv " "$FAKE_LOG")" = "2" ] || exit 1;
  FAKE_MODE=ok USAGE_FORCE_REFRESH=1 bash "$PRODUCER" </dev/null 2>/dev/null || exit 1;
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "31" ] || exit 1;
  [ ! -e "$CLAUDE_USAGE_CACHE.probe-failed" ] || exit 1;
  exit 0;
'

run_test "(28c) a non-JSON line from the CLI is skipped; CLAUDE_BIN is the fallback binary" '
  W=$(mktemp -d "$TMPDIR/usage-cache-producer.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  unset CLAUDE_USAGE_PROBE_BIN; export CLAUDE_BIN="$FAKE_CLAUDE" FAKE_MODE=garbage-then-ok;
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json"; unset USAGE_OAUTH_CMD;
  printf "{}" | bash "$PRODUCER" 2>/dev/null || exit 1;
  [ "$(jq -r ".seven_day.utilization" "$CLAUDE_USAGE_CACHE")" = "12" ] || exit 1;
  exit 0;
'

run_test "(28e) a failed probe names its reason in the WARN and the backoff marker; the cache stays byte-identical" '
  W=$(mktemp -d "$TMPDIR/usage-cache-producer.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_PROBE_BIN="$FAKE_CLAUDE" FAKE_MODE=null FAKE_LOG="$W/fake.log";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json"; unset USAGE_OAUTH_CMD;
  printf "%s" "{\"five_hour\":{\"utilization\":95},\"seven_day\":{\"utilization\":6},\"extra_usage\":{}}" > "$CLAUDE_USAGE_CACHE";
  before=$(cat "$CLAUDE_USAGE_CACHE");
  printf "{}" | bash "$PRODUCER" 2>"$W/err" || exit 1;
  grep -q "usage fetch failed (claude-usage-probe: CLI has no rate limits to report right now); keeping previous cache" "$W/err" || { cat "$W/err" >&2; exit 1; };
  [ "$(cat "$CLAUDE_USAGE_CACHE.probe-failed")" = "claude-usage-probe: CLI has no rate limits to report right now" ] || exit 1;
  printf "{}" | bash "$PRODUCER" 2>"$W/err2" || exit 1;
  grep -q "backing off.*keeping previous cache" "$W/err2" || exit 1;
  grep -q "(claude-usage-probe: CLI has no rate limits to report right now)" "$W/err2" || { cat "$W/err2" >&2; exit 1; };
  [ "$(cat "$CLAUDE_USAGE_CACHE")" = "$before" ] || exit 1;
  [ ! -e "$HUD_USAGE_SNAPSHOT" ] || exit 1;
  exit 0;
'

t3_station() {
  W=$(mktemp -d "$TMPDIR/usage-cache-producer.XXXXXX") || return 1
  export HOME="$W/home" CLAUDE_USAGE_PROBE_BIN="$FAKE_CLAUDE" FAKE_MODE=null
  export CLAUDE_USAGE_CACHE="$W/cache.json" HUD_USAGE_SNAPSHOT="$W/hud.json"
  unset USAGE_OAUTH_CMD CLAUDE_ACCOUNT_CONFIG
  mkdir -p "$HOME/.t3/caches"
  t3_login a@example.invalid
  # shellcheck source=../lib/usage-cache-identity.sh
  acct=$(. "$STATUSLINE_DIR/../lib/usage-cache-identity.sh"; current_account_hash)
  now=$(date +%s)
}
t3_login() {
  jq -n --arg e "$1" '{oauthAccount: ({accountUuid: "uuid-t3", organizationUuid: "org-1"} + if $e == "" then {} else {emailAddress: $e} end)}' > "$HOME/.claude.json"
}
t3_entry() {
  local over='{}'
  [ $# -lt 4 ] || over="$4"
  jq -n --arg id "claudeAgent$1" --argjson at "$2" --argjson windows "$3" --argjson over "$over" '
    {instanceId: $id, driver: "claudeAgent", enabled: true,
     auth: {status: "authenticated", email: "A@example.invalid", workspaceId: "org-1"},
     usageLimits: {checkedAt: ($at | todateiso8601 | sub("Z$"; ".094Z")), windows: $windows}} * $over
  ' > "$HOME/.t3/caches/claudeAgent$1.json"
}
t3_windows() {
  jq -cn --argjson five "$1" --argjson seven "$2" --argjson fable "${3:-3}" '
    [(if $five == null then empty else {id: "five_hour", label: "Session", usedPercent: $five, resetsAt: "2099-01-01T00:00:00.000Z"} end),
     {id: "seven_day", label: "Weekly", usedPercent: $seven, resetsAt: "2099-01-02T00:00:00.000Z"},
     {id: "seven_day_fable", label: "Fable", usedPercent: $fable, resetsAt: "2099-01-02T00:00:00.000Z"}]'
}
prev_cache() {
  jq -n --arg a "$acct" --argjson five "$1" --argjson seven "$2" --argjson at "$3" \
    '{account: $a, five_hour: $five, seven_day: {utilization: $seven}, extra_usage: {}, oauth_checked_at: 7, primaries_refreshed_at: $at}' > "$CLAUDE_USAGE_CACHE"
}
cache_is() {
  local got; got=$(jq -c "$1" "$CLAUDE_USAGE_CACHE")
  [ "$got" = "$2" ] || { echo "$1: want $2, got $got" >&2; return 1; }
}
produce() { printf '{}' | bash "$PRODUCER" 2>"$W/err"; }
unchanged_by() {
  local before; before=$(cat "$CLAUDE_USAGE_CACHE")
  produce || return 1
  [ "$(cat "$CLAUDE_USAGE_CACHE")" = "$before" ] || { echo "cache changed: $1" >&2; return 1; }
  grep -q "keeping previous cache" "$W/err" || { echo "no WARN: $1" >&2; return 1; }
}

run_test "(30) a failed probe falls back to the T3 Code reading, stamped with T3 read time and not with now" '
  t3_station && prev_cache "{\"utilization\":5}" 6 $((now-7200)) || exit 1;
  t3_entry "" $((now-200)) "$(t3_windows 41 52 9)"; t3_entry _chief $((now-240)) "$(t3_windows 40 52 9)";
  produce || exit 1;
  cache_is .five_hour.utilization 41 && cache_is .seven_day.utilization 52 && cache_is .primaries_refreshed_at $((now-240)) || exit 1;
  cache_is .seven_day.resets_at "\"2099-01-02T00:00:00+00:00\"" && cache_is ".model_scoped[0]|[.display_name,.utilization]" "[\"Fable\",9]" || exit 1;
  cache_is .oauth_checked_at 7 && cache_is .account "\"$acct\"" || exit 1;
  [ "$(jq -r ".seven_day.used_percentage" "$HUD_USAGE_SNAPSHOT")" = "52" ] || exit 1;
  grep -q "CLI has no rate limits to report right now.*T3 Code reading" "$W/err" || { cat "$W/err" >&2; exit 1; };
  t3_entry "" $((now-20)) "$(t3_windows 44 53 9)"; t3_entry _chief $((now-20)) "$(t3_windows 44 53 9)";
  produce || exit 1;
  grep -q "backing off" "$W/err" || exit 1;
  cache_is .seven_day.utilization 53 && cache_is .primaries_refreshed_at $((now-20)) || exit 1;
'

run_test "(30b) an exhausted T3 Code reading is carried as exhausted, and the worst entry wins" '
  t3_station && prev_cache "{\"utilization\":5}" 6 $((now-7200)) || exit 1;
  t3_entry "" $((now-20)) "$(t3_windows 10 99)"; t3_entry _a $((now-20)) "$(t3_windows 10 100)"; t3_entry _b $((now-20)) "$(t3_windows 100 99)";
  produce || exit 1;
  cache_is "[.five_hour.utilization,.seven_day.utilization]" "[100,100]" || exit 1;
'

run_test "(30g) an older entry still counts for a window that has not reset" '
  t3_station && prev_cache "{\"utilization\":5}" 6 $((now-7200)) || exit 1;
  t3_entry "" $((now-20)) "$(t3_windows 10 60)"; t3_entry _a $((now-20)) "$(t3_windows 10 60)"; t3_entry _b $((now-7200)) "$(t3_windows 10 100)";
  produce && cache_is .seven_day.utilization 100 || exit 1;
  prev_cache "{\"utilization\":5}" 6 $((now-7200));
  t3_entry _b $((now-7200)) "$(t3_windows 10 100 | jq -c "map(.resetsAt = \"2000-01-01T00:00:00.000Z\")")";
  produce && cache_is .seven_day.utilization 60 || exit 1;
'

run_test "(30h) the T3 Code fallback does not carry another account OAuth check time" '
  t3_station && acct=0000 && prev_cache "{\"utilization\":5}" 6 $((now-7200)) || exit 1;
  t3_entry "" $((now-20)) "$(t3_windows 10 60)"; t3_entry _a $((now-20)) "$(t3_windows 10 60)";
  produce && cache_is .seven_day.utilization 60 && cache_is .oauth_checked_at null || exit 1;
'

run_test "(30c) an entry that a streamed tick re-dated does not make an old reading fresh" '
  t3_station && prev_cache "{\"utilization\":5}" 100 $((now-3600)) || exit 1;
  t3_entry "" $((now-5)) "$(t3_windows 10 60)"; t3_entry _a $((now-7200)) "$(t3_windows 9 60)"; t3_entry _b $((now-7200)) "$(t3_windows 9 60)";
  unchanged_by "one fresh of three" || exit 1;
  rm "$HOME/.t3/caches/claudeAgent_b.json"; unchanged_by "one fresh of two" || exit 1;
  rm "$HOME/.t3/caches/claudeAgent_a.json"; unchanged_by "a single entry" || exit 1;
'

run_test "(30d) a T3 Code entry that is not a confirmed reading of this account is not used" '
  t3_station && prev_cache "{\"utilization\":5}" 100 $((now-3600)) || exit 1;
  good=$(t3_windows 10 60);
  for over in "{\"auth\":{\"email\":\"b@example.invalid\"}}" "{\"auth\":{\"workspaceId\":\"org-2\"}}" "{\"auth\":{\"workspaceId\":null}}" \
    "{\"auth\":{\"status\":\"unauthenticated\"}}" "{\"driver\":\"codex\"}" "{\"enabled\":false}" \
    "{\"usageLimits\":{\"unavailable\":{\"reason\":\"probeFailed\"}}}" "{\"usageLimits\":{\"needsUsageAccess\":true}}" \
    "{\"usageLimits\":{\"windows\":[]}}" "{\"usageLimits\":{\"checkedAt\":\"soon\"}}" "{\"usageLimits\":{\"checkedAt\":\"2099-01-01T00:00:00.000Z\"}}" \
    "{\"usageLimits\":{\"windows\":[{\"id\":\"seven_day\",\"usedPercent\":60},{\"id\":\"five_hour\",\"usedPercent\":\"87\"}]}}"; do
    t3_entry "" $((now-5)) "$good" "$over"; t3_entry _a $((now-5)) "$good" "$over";
    unchanged_by "$over" || exit 1;
  done;
  t3_entry "" $((now-5)) "$good"; printf "{\"driver\":" > "$HOME/.t3/caches/claudeAgent_a.json"; unchanged_by "torn file" || exit 1;
  t3_entry _a $((now-5)) "$good"; t3_login ""; unchanged_by "no login email" || exit 1;
  t3_login a@example.invalid; produce && cache_is .seven_day.utilization 60 || exit 1;
'

run_test "(30e) a T3 Code reading with no session window keeps a five_hour reading that is still in force" '
  t3_station && prev_cache "{\"utilization\":100,\"resets_at\":\"2099-01-01T00:00:00+00:00\"}" 6 $((now-3600)) || exit 1;
  t3_entry "" $((now-5)) "$(t3_windows null 7)"; t3_entry _a $((now-5)) "$(t3_windows null 7)";
  produce || exit 1;
  cache_is "[.five_hour.utilization,.seven_day.utilization]" "[100,7]" || exit 1;
  prev_cache "{\"utilization\":100}" 6 $((now-3600)); produce && cache_is .five_hour.utilization 100 || exit 1;
  cache_is ".five_hour.resets_at|sub(\"\\\\+00:00\";\"Z\")|fromdateiso8601" $((now+14400)) || exit 1;
  prev_cache "{\"utilization\":100,\"resets_at\":\"$((now+60))\"}" 6 $((now-18001)); produce && cache_is .five_hour.utilization 100 || exit 1;
  prev_cache "{\"utilization\":100,\"resets_at\":\"$((now-60))\"}" 6 $((now-3600)); produce && cache_is .five_hour "{}" || exit 1;
  prev_cache "{\"utilization\":100,\"resets_at\":\"2020-01-01T00:00:00Z\"}" 6 $((now-3600)); produce && cache_is .five_hour "{}" || exit 1;
  prev_cache "{\"utilization\":100}" 6 $((now-18001)); produce && cache_is .five_hour "{}" || exit 1;
'

run_test "(30f) a T3 Code reading older than the cache changes nothing, and a live probe wins over T3 Code" '
  t3_station && prev_cache "{\"utilization\":95}" 96 $((now-60)) || exit 1;
  t3_entry "" $((now-120)) "$(t3_windows 1 2)"; t3_entry _a $((now-120)) "$(t3_windows 1 2)";
  unchanged_by "older reading" || exit 1;
  rm -f "$CLAUDE_USAGE_CACHE.probe-failed";
  t3_entry "" $((now-5)) "$(t3_windows 1 2)"; t3_entry _a $((now-5)) "$(t3_windows 1 2)";
  export FAKE_MODE=ok; produce && cache_is "[.five_hour.utilization,.seven_day.utilization]" "[31,12]" || exit 1;
  [ "$(jq .primaries_refreshed_at "$CLAUDE_USAGE_CACHE")" -ge "$now" ] || exit 1;
'

run_test "(28d) a malformed five_hour window is not read as idle: previous five_hour kept, primaries not stamped" '
  W=$(mktemp -d "$TMPDIR/usage-cache-producer.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_PROBE_BIN="$FAKE_CLAUDE" FAKE_MODE=malformed FAKE_LOG="$W/fake.log";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json"; unset USAGE_OAUTH_CMD;
  printf "%s" "{\"five_hour\":{\"utilization\":95},\"seven_day\":{\"utilization\":6},\"extra_usage\":{}}" > "$CLAUDE_USAGE_CACHE";
  printf "{}" | bash "$PRODUCER" 2>/dev/null || exit 1;
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "95" ] || exit 1;
  [ "$(jq -r ".seven_day.utilization" "$CLAUDE_USAGE_CACHE")" = "12" ] || exit 1;
  jq -e ".primaries_refreshed_at == null" "$CLAUDE_USAGE_CACHE" >/dev/null || exit 1;
  exit 0;
'

run_test "(29) model_scoped survives a stdin-rates rewrite and an oauth answer without it" '
  W=$(mktemp -d "$TMPDIR/usage-cache-producer.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json"; export HUD_USAGE_SNAPSHOT="$W/hud.json"; export USAGE_CACHE_TTL=0;
  unset USAGE_OAUTH_CMD;
  printf "%s" "{\"five_hour\":{\"utilization\":5},\"seven_day\":{\"utilization\":6},\"extra_usage\":{},\"model_scoped\":[{\"display_name\":\"Fable\",\"utilization\":9}]}" > "$CLAUDE_USAGE_CACHE";
  printf "%s" "{\"rate_limits\":{\"five_hour\":{\"utilization\":10,\"resets_at\":\"R5\"},\"seven_day\":{\"utilization\":11,\"resets_at\":\"R7\"}}}" | bash "$PRODUCER" || exit 1;
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "10" ] || exit 1;
  [ "$(jq -r ".model_scoped[0].display_name" "$CLAUDE_USAGE_CACHE")" = "Fable" ] || exit 1;
  stub="$W/stub.sh"; printf "%s\n" "#!/usr/bin/env bash" "echo \"{\\\"five_hour\\\":{\\\"utilization\\\":20},\\\"seven_day\\\":{\\\"utilization\\\":21}}\"" > "$stub";
  chmod +x "$stub"; export USAGE_OAUTH_CMD="$stub" USAGE_FORCE_REFRESH=1;
  printf "{}" | bash "$PRODUCER" || exit 1;
  [ "$(jq -r ".five_hour.utilization" "$CLAUDE_USAGE_CACHE")" = "20" ] || exit 1;
  [ "$(jq -r ".model_scoped[0].display_name" "$CLAUDE_USAGE_CACHE")" = "Fable" ] || exit 1;
  exit 0;
'

si_station() {
  t3_station || return 1
  export FAKE_MODE=ok FAKE_LOG="$W/fake.log"
  week=604800; fri=$((now+108000)); sat=$((fri+104400))
  si_reset
}
si_reset() { rm -f "$CLAUDE_USAGE_CACHE.probe-failed"; prev_cache '{"utilization":5}' 6 $((now-28800)); }
si_ours() {
  FAKE_SEVEN=$(jq -cn --argjson p "$1" --argjson end "$2" '{utilization: $p, resets_at: ($end | todateiso8601 | sub("Z$"; "+00:00"))}')
  export FAKE_SEVEN
}
si_t3() {
  t3_entry "$1" $((now-$2)) "$(jq -cn --argjson p "$3" --argjson end "$4" \
    '[{id: "seven_day", label: "Weekly", usedPercent: $p, resetsAt: ($end | todateiso8601 | sub("Z$"; ".000Z"))}]')" ${5:+"$5"}
}
si_stored() {
  produce || return 1
  cache_is .seven_day.utilization "$1" || return 1
  local rc=0
  grep -q -E "another sign-in|too old to tell" "$W/err" || rc=$?
  [ "$rc" = 1 ] || { cat "$W/err" >&2; return 1; }
}
si_refused() {
  cp "$CLAUDE_USAGE_CACHE" "$W/before" || return 1
  produce || return 1
  cmp -s "$W/before" "$CLAUDE_USAGE_CACHE" || { echo "cache changed" >&2; return 1; }
  [ ! -e "$HUD_USAGE_SNAPSHOT" ] || { echo "hud written" >&2; return 1; }
  grep -q "$1" "$W/err" || { echo "no warning: $1" >&2; cat "$W/err" >&2; return 1; }
  ! grep -q -E "@|uuid-t3|org-1" "$W/err"
}

run_test "(31) a reading whose week ends at another time than the fresh T3 Code figure is not stored; T3 Code figure is, with one warning" '
  si_station || exit 1;
  si_ours 99 $fri; si_t3 "" 60 15 $sat; si_t3 _chief 60 15 $sat;
  produce || exit 1;
  cache_is .seven_day.utilization 15 && cache_is .primaries_refreshed_at $((now-60)) && cache_is .oauth_checked_at 7 || exit 1;
  [ "$(jq -r .seven_day.used_percentage "$HUD_USAGE_SNAPSHOT")" = "15" ] || exit 1;
  [ "$(grep -c "^WARN" "$W/err")" = "1" ] || { cat "$W/err" >&2; exit 1; };
  grep -q "the reading belongs to another sign-in than T3 Code.*using the T3 Code reading" "$W/err" || { cat "$W/err" >&2; exit 1; };
  ! grep -q -E "@|uuid-t3|org-1" "$W/err"
'

run_test "(31b) the same again right after, T3 Code unchanged: the refused figure is still not stored, with or without the backoff" '
  si_station || exit 1;
  si_ours 99 $fri; si_t3 "" 60 15 $sat; si_t3 _chief 60 15 $sat;
  produce || exit 1;
  produce || exit 1;
  cache_is .seven_day.utilization 15 || exit 1;
  [ "$(grep -c "^argv " "$FAKE_LOG")" = "1" ] || { echo "the backoff did not hold the probe back" >&2; exit 1; };
  USAGE_FORCE_REFRESH=1 produce || exit 1;
  cache_is .seven_day.utilization 15 && [ "$(grep -c "^argv " "$FAKE_LOG")" = "2" ] || exit 1;
'

run_test "(31c) a refused reading with no usable T3 Code majority keeps the previous figure" '
  si_station || exit 1;
  si_ours 99 $fri; si_t3 "" 60 15 $sat;
  si_refused "another sign-in than T3 Code.*keeping previous cache" || exit 1;
  si_refused "another sign-in than T3 Code.*backing off" || exit 1;
'

run_test "(32) another week end and a T3 Code figure over 6 hours old: nothing new is stored, T3 Code old percentage included" '
  si_station || exit 1;
  si_ours 99 $fri; si_t3 "" 25200 15 $sat; si_t3 _chief 25200 15 $sat;
  si_refused "figure is too old to tell which sign-in is in use" || exit 1;
  si_refused "too old to tell which sign-in is in use.*backing off.*keeping previous cache" || exit 1;
  USAGE_FORCE_REFRESH=1 si_refused "figure is too old to tell which sign-in is in use" || exit 1;
'

run_test "(33) a 34-day-old leftover with our week end never vouches against a fresh profile" '
  si_station || exit 1;
  si_ours 99 $fri; si_t3 "" 60 15 $sat; si_t3 _old $((34*86400)) 15 $((fri-5*week));
  si_refused "another sign-in than T3 Code" || exit 1;
'

run_test "(34) the same week end a few minutes apart is the same sign-in, however old T3 Code figure is" '
  si_station || exit 1;
  si_ours 30 $sat; si_t3 "" 32400 15 $((sat+300));
  si_stored 30 || exit 1;
'

run_test "(35) a week end that has passed still tells the account: our next week, T3 Code last week" '
  si_station || exit 1;
  si_ours 2 $sat; si_t3 "" 32400 95 $((sat-week));
  si_stored 2 || exit 1;
'

run_test "(36) our week ended a minute ago and T3 Code already shows the next one" '
  si_station || exit 1;
  si_ours 95 $((now-60)); si_t3 "" 60 2 $((now-60+week)); si_t3 _chief 60 2 $((now-60+week));
  si_stored 95 || exit 1;
'

run_test "(37) a reading matching either fresh profile of this login is stored" '
  si_station || exit 1;
  si_ours 30 $fri; si_t3 "" 60 15 $fri; si_t3 _b 60 40 $sat;
  si_stored 30 || exit 1;
  si_reset; si_ours 31 $sat; si_stored 31 || exit 1;
'

run_test "(38) no T3 Code folder, or only a 34-day-old leftover with another week end: the reading is stored" '
  si_station || exit 1;
  si_ours 30 $fri; rm -rf "$HOME/.t3";
  si_stored 30 || exit 1;
  mkdir -p "$HOME/.t3/caches"; si_reset; si_t3 _old $((34*86400)) 15 $sat;
  si_stored 30 || exit 1;
'

run_test "(39) the week ends match up to one hour after whole weeks are taken off, on both sides" '
  si_station || exit 1;
  si_ours 30 $sat;
  for off in 3600 -3600; do
    si_reset; si_t3 "" 60 15 $((sat-3*week+off)); si_stored 30 || { echo "offset $off" >&2; exit 1; };
  done;
  rm -f "$HUD_USAGE_SNAPSHOT";
  for off in 3601 -3601; do
    si_reset; si_t3 "" 60 15 $((sat-3*week+off)); si_refused "another sign-in" || { echo "offset $off" >&2; exit 1; };
  done;
'

run_test "(40) 6 hours divides the two warnings, 7 days ends a leftover say, and the last checked profile speaks for an all-stale set" '
  si_station || exit 1;
  si_ours 30 $fri;
  si_t3 "" 21300 15 $sat; si_refused "another sign-in" || exit 1;
  si_reset; si_t3 "" 21900 15 $sat; si_refused "too old to tell" || exit 1;
  si_reset; si_t3 "" $((6*86400)) 15 $sat; si_refused "too old to tell" || exit 1;
  si_reset; si_t3 "" 25200 15 $sat; si_t3 _b 36000 15 $fri; si_refused "too old to tell" || exit 1;
  si_reset; si_t3 "" 36000 15 $sat; si_t3 _b 25200 15 $fri; si_stored 30 || exit 1;
  rm -f "$HUD_USAGE_SNAPSHOT";
  si_reset; si_t3 "" 60 15 $sat; si_t3 _b 25200 15 $fri "{\"auth\":{\"email\":\"b@example.invalid\"}}"; si_refused "another sign-in" || exit 1;
  si_reset; rm -f "$HOME/.t3/caches/claudeAgent_b.json"; printf "{\"driver\":" > "$HOME/.t3/caches/claudeAgent_a.json";
  si_refused "another sign-in" || exit 1;
  rm -f "$HOME/.t3/caches/claudeAgent_a.json"; si_reset; si_t3 "" $((8*86400)) 15 $sat; si_stored 30 || exit 1;
'

run_test "(41) a T3 Code profile that does not count, or a week end nobody can read, leaves the reading as before" '
  si_station || exit 1;
  si_ours 30 $fri;
  for over in "{\"auth\":{\"status\":\"unauthenticated\"}}" "{\"driver\":\"codex\"}" "{\"enabled\":false}" \
    "{\"usageLimits\":{\"checkedAt\":\"2099-01-01T00:00:00.000Z\"}}" "{\"usageLimits\":{\"checkedAt\":\"soon\"}}" \
    "{\"usageLimits\":{\"windows\":[]}}" "{\"usageLimits\":{\"windows\":[{\"id\":\"seven_day\",\"usedPercent\":15,\"resetsAt\":\"soon\"}]}}"; do
    si_reset; si_t3 "" 60 15 $sat "$over"; si_stored 30 || { echo "counted: $over" >&2; exit 1; };
  done;
  si_t3 "" 60 15 $sat;
  si_reset; FAKE_SEVEN="{\"utilization\":30,\"resets_at\":null}"; si_stored 30 || exit 1;
  si_reset; unset FAKE_SEVEN; si_stored 12 || exit 1;
'

run_test "(42) a reading from the USAGE_OAUTH_CMD seam goes through the same comparison" '
  si_station || exit 1;
  si_t3 "" 60 15 $sat; si_t3 _chief 60 15 $sat;
  stub="$W/stub.sh"; export USAGE_OAUTH_CMD="$stub";
  end=$(jq -rn --argjson end $fri "\$end | todateiso8601 | sub(\"Z\$\"; \".123456+00:00\")");
  printf "%s\n" "#!/usr/bin/env bash" "cat <<JSON" "{\"seven_day\":{\"utilization\":99,\"resets_at\":\"$end\"}}" "JSON" > "$stub"; chmod +x "$stub";
  si_refused "another sign-in than T3 Code.*keeping previous cache" || exit 1;
  [ ! -e "$CLAUDE_USAGE_CACHE.probe-failed" ] || exit 1;
'

run_test "(43) a fresh profile of another login does not refuse a reading that matches our own older figure, and nothing old takes its place" '
  si_station || exit 1;
  other="{\"auth\":{\"email\":\"b@example.invalid\",\"workspaceId\":\"org-2\"}}";
  si_t3 "" 25200 15 $sat; si_t3 _chief 25200 15 $sat; si_t3 _b 60 40 $((sat-2*86400)) "$other";
  si_ours 90 $sat; si_stored 90 || exit 1;
  si_reset; rm -f "$HUD_USAGE_SNAPSHOT"; si_ours 99 $fri;
  si_refused "too old to tell which sign-in is in use.*keeping previous cache" || exit 1;
'

run_test "(44) an unconfirmed T3 Code entry does not refuse a reading" '
  si_station || exit 1;
  si_ours 30 $fri;
  for over in "{\"usageLimits\":{\"unavailable\":{\"reason\":\"probeFailed\"}}}" "{\"usageLimits\":{\"needsUsageAccess\":true}}"; do
    si_reset; si_t3 "" 60 15 $sat "$over"; si_stored 30 || { echo "counted: $over" >&2; exit 1; };
  done;
'

run_test "(45) a stale profile cannot supply a higher percentage on a conflict or break a tie in favor of old data" '
  si_station || exit 1;
  si_ours 99 $fri; si_t3 "" 60 15 $sat; si_t3 _old 25200 88 $sat;
  si_refused "another sign-in" || exit 1;
  si_t3 _chief 60 15 $sat;
  produce && cache_is .seven_day.utilization 15 || exit 1;
'

run_test "(46) a different login alone cannot veto our reading or confirm its own reset for us" '
  si_station || exit 1;
  si_t3 _b 60 40 $sat "{\"auth\":{\"email\":\"b@example.invalid\",\"workspaceId\":\"org-2\"}}";
  si_ours 30 $fri; si_stored 30 || exit 1;
  si_reset; rm -f "$HUD_USAGE_SNAPSHOT"; si_t3 "" 60 15 $fri;
  si_ours 31 $sat; si_refused "another sign-in" || exit 1;
'

run_test "(47) a profile with no usable weekly percentage cannot veto the reading" '
  si_station || exit 1;
  si_ours 30 $fri;
  for bad in null 101 -1 "\"15\""; do
    si_reset; si_t3 "" 60 "$bad" $sat; si_stored 30 || exit 1;
  done;
'

run_test "a reading rounded up to 100 counts as 99 while something is left" '
  W=$(mktemp -d "$TMPDIR/usage-cache-producer-exact.XXXXXX") || exit 1; export HOME="$W/home"; mkdir -p "$HOME";
  export CLAUDE_USAGE_CACHE="$W/cache.json" HUD_USAGE_SNAPSHOT="$W/hud.json" USAGE_OAUTH_CMD="$W/stub.sh" USAGE_FORCE_REFRESH=1;
  printf "%s\n" "#!/usr/bin/env bash" "cat \"$W/answer\"" > "$W/stub.sh"; chmod +x "$W/stub.sh";
  while read -r whole exact want; do
    jq -n --argjson w "$whole" --argjson e "$exact" "{five_hour: {utilization: 5}, seven_day: {utilization: \$w, utilization_precise: \$e}}" > "$W/answer";
    printf "{}" | bash "$PRODUCER";
    got=$(jq -r .seven_day.utilization "$CLAUDE_USAGE_CACHE");
    [ "$got" = "$want" ] || { echo "$whole with $exact exact: stored $got, expected $want"; exit 1; };
  done <<< "100 99.9 99
100 100 100
100 null 100
100 40 100
99 100 99
62 61.4 62";
'

if [ "$_failures" -eq 0 ]; then
  echo "OK: all cases passed"
  exit 0
else
  echo "FAIL: $_failures case(s) failed"
  exit 1
fi
