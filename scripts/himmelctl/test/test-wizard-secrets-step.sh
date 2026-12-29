#!/usr/bin/env bash
# test-wizard-secrets-step.sh: the install wizard collects secrets with a masked prompt, keep/set/skip per key, and records status only in the answers.
set -uo pipefail

export HIMMEL_SECRETS_KEYRING=off

repo_root=$(git rev-parse --show-toplevel)
wizard="$repo_root/scripts/himmelctl/bin.js"
driver="$repo_root/scripts/himmelctl/test/pty-drive.py"
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 required" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FAIL: jq required" >&2; exit 1; }
fail() {
  echo "FAIL: $1 (driver rc=${rc:-?})" >&2
  [ -z "${c:-}" ] || [ ! -f "$c/transcript" ] || { echo "--- transcript tail ---" >&2; tail -c 800 "$c/transcript" | cat -v >&2; }
  exit 1
}
node_bin=$(command -v node)

t=$(mktemp -d "${TMPDIR:-/tmp}/wizard-secrets-step.XXXXXX") || exit 1
trap 'rm -rf "$t"' EXIT

canary="canary$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')"
scrub=(-u CLAUDECODE); for v in $(compgen -e | grep -E "^(CLAUDE_CODE_|JIRA_|TELEGRAM_)" || true); do scrub+=(-u "$v"); done
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
sha_of() { sha256sum "$1" | cut -d' ' -f1; }

run_case() {
  local name="$1" rules="$2"; shift 2
  c="$t/$name"; mkdir -p "$c/home" "$c/himmel/scripts" "$c/proj" "$c/cache" || fail "cannot create wizard fixture"
  cat > "$c/himmel/scripts/adopt.sh" <<'STUB' || fail "cannot write adopt fixture"
#!/usr/bin/env bash
: > "$HIMMELCTL_REPO_ROOT/adopt-ran"
STUB
  git -C "$c/himmel" init -q; printf '.env\n' > "$c/himmel/.gitignore"; git -C "$c/proj" init -q; printf '.env\n' > "$c/proj/.gitignore"
  printf '%s' "$rules" > "$c/rules.json" || fail "cannot write wizard answers"
  rc=0
  ( cd "$c/proj" && env -i PATH="$PATH" TMPDIR="$c" \
      HOME="$c/home" USERPROFILE="$c/home" HIMMELCTL_CACHE_DIR="$c/cache" \
      HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_CONFIG_AUDIT_ENV_FILE="$c/no-dotenv" \
      HIMMEL_PROVENANCE_DIR="$c/prov" HIMMEL_SECRETS_KEYRING=off CLAUDE_GLM_CONFIG_DIR="$c/glm" \
      HIMMEL_LUNA_CONFIG_PATH="$c/cache/luna-config.json" HIMMELCTL_REPO_ROOT="$c/himmel" \
      HIMMELCTL_PROFILES_DIR="$c/profiles" HIMMELCTL_BIN_DIR="$c/bin" HIMMELCTL_UI_HANDOFF=0 \
      HIMMELCTL_INTERACTIVE=1 HIMMEL_USER_SCOPE_INSTALL=1 "$@" \
      python3 "$driver" "$c/transcript" "$c/rules.json" -- "$node_bin" "$wizard" install ) >/dev/null 2>&1 || rc=$?
}
answers() { jq -r "$1" "$c/profiles/${2:-answers}.install-profile.json"; }

for answer in n y; do
  run_case "confirm-$answer" '[["[?] scope ", "user"],["[?] lanes ", "none"],["Proceed[?]", "'"$answer"'"]]'
  [ "$rc" -eq 0 ] || fail "confirm-$answer: wizard exited $rc, want 0"
  grep -qF 'Proceed? [Y/n]' "$c/transcript" || fail "confirm-$answer: wizard did not ask for confirmation"
  if [ "$answer" = n ]; then
    grep -qF 'declined; nothing run' "$c/transcript" || fail "confirm-n: expected a decline"
    [ ! -e "$c/himmel/adopt-ran" ] || fail "confirm-n: adopt ran"
    [ ! -e "$c/cache/install-profile.json" ] || fail "confirm-n: a declined install wrote a record"
    echo "ok: confirm-n exits zero without running adopt or recording an install"
  else
    [ -f "$c/himmel/adopt-ran" ] || fail "confirm-y: adopt did not run"
    jq -e '.profile == "starter" and .scope == "user"' "$c/cache/install-profile.json" >/dev/null \
      || fail "confirm-y: the install record must contain the confirmed answers"
    echo "ok: confirm-y runs adopt and records the confirmed answers"
  fi
done

rules_j4='[["JIRA_API_TOKEN value", "'"$canary"'"],["JIRA_API_TOKEN \\[", "set"],["walk through secrets", "run"],["Proceed\\?", "n"],["save this install profile", "answers"]]'

printf 'typed: %s\n' "$canary" > "$t/echoed.txt"
grep -qF "$canary" "$t/echoed.txt" || fail "control: the canary scan must find a planted echo"
echo "ok: control — canary scan finds a planted echo"

run_case j4 "$rules_j4"
[ "$rc" -eq 0 ] || fail "j4: wizard exited $rc, want 0"
[ -f "$c/transcript" ] || fail "j4: no transcript (rc=$rc)"
grep -qF "$canary" "$c/transcript" && fail "j4: the canary appears in the terminal transcript (echoed)"
grep -qF "•" "$c/transcript" || fail "j4: no mask character shown at the value prompt"
[ -f "$c/himmel/.env" ] || fail "j4: store file $c/himmel/.env was not written"
grep -qxF "JIRA_API_TOKEN=$canary" "$c/himmel/.env" || fail "j4: store lacks the canary line"
[ "$(mode_of "$c/himmel/.env")" = "600" ] || fail "j4: store mode is $(mode_of "$c/himmel/.env"), want 600"
[ "$(answers '.secrets.JIRA_API_TOKEN')" = "set" ] || fail "j4: answers.secrets.JIRA_API_TOKEN is not 'set'"
grep -qF "$canary" "$c/profiles/answers.install-profile.json" && fail "j4: the canary leaked into the answers file"
sum1=$(sha_of "$c/himmel/.env")
echo "ok: J4 masked entry — no echo, store 0600 holds it, answers say set"

rc=0
( cd "$c/proj" && env "${scrub[@]}" HOME="$c/home" USERPROFILE="$c/home" HIMMELCTL_CACHE_DIR="$c/cache" \
    HIMMEL_LUNA_CONFIG_PATH="$c/cache/luna-config.json" HIMMELCTL_REPO_ROOT="$c/himmel" HIMMELCTL_INTERACTIVE=1 \
    HIMMELCTL_PROFILES_DIR="$c/profiles" \
    python3 "$driver" "$c/transcript2" <(printf '%s' '[["walk through secrets", "run"],["Proceed\\?", "n"],["save this install profile", "again"]]') \
    -- "$node_bin" "$wizard" install ) >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] || fail "j4 re-run: wizard exited $rc, want 0"
[ "$(sha_of "$c/himmel/.env")" = "$sum1" ] || fail "j4: re-run changed the store (must stay byte-identical)"
[ "$(answers '.secrets.JIRA_API_TOKEN' again)" = "kept" ] || fail "j4: re-run answers.secrets.JIRA_API_TOKEN is not 'kept'"
grep -qF "set (from himmel-env)" "$c/transcript2" || fail "j4: re-run did not show 'set (from himmel-env)'"
grep -qF "$canary" "$c/transcript2" && fail "j4: re-run transcript shows the canary"
echo "ok: J4 re-run — kept, store byte-identical"

mkdir -p "$t/j6a/himmel"
printf 'JIRA_BASE_URL=<your-jira-url>\nJIRA_EMAIL=ops@example.com\nJIRA_API_TOKEN=fixture-secret-sentinel\n' > "$t/j6a/pre.env"
c="$t/j6a"; mkdir -p "$c/home" "$c/himmel" "$c/proj" "$c/cache"
git -C "$c/himmel" init -q; printf '.env\n' > "$c/himmel/.gitignore"; git -C "$c/proj" init -q; printf '.env\n' > "$c/proj/.gitignore"
cp "$c/pre.env" "$c/himmel/.env"; chmod 600 "$c/himmel/.env"
sum_pre=$(sha_of "$c/himmel/.env")
printf '%s' '[["walk through secrets", "run"],["Proceed\\?", "n"],["save this install profile", "answers"]]' > "$c/rules.json"
rc=0
( cd "$c/proj" && env "${scrub[@]}" HOME="$c/home" USERPROFILE="$c/home" HIMMELCTL_CACHE_DIR="$c/cache" \
    HIMMEL_LUNA_CONFIG_PATH="$c/cache/luna-config.json" HIMMELCTL_REPO_ROOT="$c/himmel" HIMMELCTL_INTERACTIVE=1 \
    HIMMELCTL_PROFILES_DIR="$c/profiles" \
    python3 "$driver" "$c/transcript" "$c/rules.json" -- "$node_bin" "$wizard" install ) >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] || fail "j6a: wizard exited $rc, want 0"
grep -qF "JIRA_BASE_URL [" "$c/transcript" && fail "j6a: config-class JIRA_BASE_URL was prompted as a secret"
grep -qF "ops@example.com" "$c/transcript" && fail "j6a: a stored value was printed"
[ "$(answers '.secrets.JIRA_API_TOKEN')" = "kept" ] || fail "j6a: JIRA_API_TOKEN not 'kept'"
[ "$(answers '.secrets.JIRA_EMAIL')" = "null" ] || fail "j6a: config-class JIRA_EMAIL must not be collected as a secret"
[ "$(answers '.secrets.JIRA_BASE_URL')" = "null" ] || fail "j6a: config-class JIRA_BASE_URL must not be collected as a secret"
[ "$(sha_of "$c/himmel/.env")" = "$sum_pre" ] || fail "j6a: accepting the defaults changed the existing .env"
echo "ok: J6 existing .env reused, config keys excluded, defaults leave it byte-identical"

c="$t/j6b"; mkdir -p "$c/home" "$c/himmel" "$c/proj" "$c/cache"
git -C "$c/himmel" init -q; git -C "$c/proj" init -q; printf '.env\n' > "$c/proj/.gitignore"
printf '%s' "$rules_j4" > "$c/rules.json"
rc=0
( cd "$c/proj" && env "${scrub[@]}" HOME="$c/home" USERPROFILE="$c/home" HIMMELCTL_CACHE_DIR="$c/cache" \
    HIMMEL_LUNA_CONFIG_PATH="$c/cache/luna-config.json" HIMMELCTL_REPO_ROOT="$c/himmel" HIMMELCTL_INTERACTIVE=1 \
    HIMMELCTL_PROFILES_DIR="$c/profiles" \
    python3 "$driver" "$c/transcript" "$c/rules.json" -- "$node_bin" "$wizard" install ) >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] || fail "j6b: wizard exited $rc, want 0"
[ ! -e "$c/himmel/.env" ] || fail "j6b: wrote a .env that git does not ignore"
grep -qF "not ignored" "$c/transcript" || fail "j6b: no 'not ignored' refusal shown"
[ "$(answers '.secrets.JIRA_API_TOKEN')" = "skipped" ] || fail "j6b: refused write not recorded as 'skipped'"
grep -qF "$canary" "$c/transcript" && fail "j6b: transcript shows the canary"
echo "ok: J6 un-ignored work-tree .env refused, nothing written"

c="$t/cc"; mkdir -p "$c/home" "$c/himmel" "$c/proj" "$c/cache"
printf '%s' "$rules_j4" > "$c/rules.json"
rc=0
( cd "$c/proj" && HOME="$c/home" USERPROFILE="$c/home" HIMMELCTL_CACHE_DIR="$c/cache" \
    HIMMEL_LUNA_CONFIG_PATH="$c/cache/luna-config.json" HIMMELCTL_REPO_ROOT="$c/himmel" HIMMELCTL_INTERACTIVE=1 CLAUDECODE=1 \
    HIMMELCTL_PROFILES_DIR="$c/profiles" \
    python3 "$driver" "$c/transcript" "$c/rules.json" -- "$node_bin" "$wizard" install ) >/dev/null 2>&1 || rc=$?
grep -qF "secrets step refused" "$c/transcript" || fail "cc: CLAUDECODE=1 did not refuse the secrets step"
[ ! -e "$c/himmel/.env" ] || fail "cc: wrote a store file despite the refusal"
[ "$(answers '.secretsWalk')" = "skip" ] || fail "cc: refused step must leave secretsWalk=skip"
echo "ok: CLAUDECODE=1 refuses the secrets step"

bad="$t/bad-profile.json"
jq --arg v "$canary" '.secrets = {"JIRA_API_TOKEN": $v}' "$t/j4/profiles/again.install-profile.json" > "$bad"
out=$(cd "$t/j4/proj" && HOME="$t/j4/home" USERPROFILE="$t/j4/home" HIMMEL_LUNA_CONFIG_PATH="$t/j4/cache/luna-config.json" HIMMELCTL_CACHE_DIR="$t/j4/cache" HIMMELCTL_REPO_ROOT="$t/j4/himmel" "$node_bin" "$wizard" install --dry-run --from-profile "$bad" 2>&1) && rcb=0 || rcb=$?
[ "$rcb" -ne 0 ] || fail "loadProfile: a value under secrets was accepted"
printf '%s' "$out" | grep -qF "$canary" && fail "loadProfile: the refusal message echoed the value"
printf '%s' "$out" | grep -qF "secrets" || fail "loadProfile: refusal does not name the secrets field"
echo "ok: loadProfile refuses anything but a status under secrets"
manifest="$repo_root/scripts/himmelctl/lib/secrets-manifest.json"
grep -qE '\.exe' "$manifest" && fail "manifest: a row still names an .exe"
jq -e '.secrets[] | select(.name == "GEMINI_API_KEY" and .collect == "card")' "$manifest" >/dev/null \
  || fail "manifest: no card row for GEMINI_API_KEY"
grep -qE "^  GEMINI_API_KEY: \{ kind: 'process-env' \}," "$repo_root/scripts/himmelctl/lib/config-feed.js" \
  || fail "config-feed: no presence source for GEMINI_API_KEY"
echo "ok: manifest — card row present, no Windows wording"

run_case unasked '[["\\? profile", "luna"],["walk through secrets", "run"],["Proceed\\?", "n"],["save this install profile", "answers"]]'
[ "$rc" -eq 0 ] || fail "unasked: wizard exited $rc, want 0"
[ "$(answers '.secrets.GEMINI_API_KEY')" = "card" ] || fail "unasked: control — the walk did not reach the cards"
grep -qF "walk through secrets" "$c/transcript" || fail "unasked: control — the transcript cannot be read"
for k in PERPLEXITY_API_KEY XAI_API_KEY; do
  if grep -qF "$k" "$c/transcript"; then
    fail "unasked: setup still names $k"
  else
    [ "$?" -eq 1 ] || fail "unasked: cannot check the transcript for $k"
  fi
  [ "$(answers ".secrets | has(\"$k\")")" = "false" ] || fail "unasked: the answers file records $k"
  jq -e --arg k "$k" '.stationSecrets[] | select(.name == $k)' "$manifest" >/dev/null || fail "manifest: $k is no longer a known name"
done
echo "ok: setup does not ask for the Perplexity and xAI keys, both names stay known"

mkdir -p "$t/j4/himmel/scripts"
printf 'exit 0\n' > "$t/j4/himmel/scripts/adopt.sh"
load_saved() {
  jq "$1" "$t/j4/profiles/again.install-profile.json" > "$t/saved-profile.json" || fail "loadProfile: cannot prepare saved answers"
  out=$(cd "$t/j4/proj" && HOME="$t/j4/home" USERPROFILE="$t/j4/home" HIMMEL_LUNA_CONFIG_PATH="$t/j4/cache/luna-config.json" HIMMELCTL_CACHE_DIR="$t/j4/cache" HIMMELCTL_REPO_ROOT="$t/j4/himmel" "$node_bin" "$wizard" install --dry-run --from-profile "$t/saved-profile.json" 2>&1)
}
load_saved '.secrets += {"PERPLEXITY_API_KEY": "card", "XAI_API_KEY": "card"}' || fail "loadProfile: a saved answer with both old names was refused: $out"
for k in NO_SUCH_KEY OPENROUTER_API_KEY; do
  load_saved ".secrets += {\"$k\": \"card\"}" && fail "loadProfile: $k was accepted, setup never asked for it"
  grep -qF "unknown secret '$k'" <<<"$out" || fail "loadProfile: the refusal does not name $k"
done
echo "ok: a saved answer with both old names loads, a name that setup never asked for is refused"
echo "ALL PASS"
