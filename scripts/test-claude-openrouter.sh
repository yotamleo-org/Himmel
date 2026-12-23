#!/usr/bin/env bash
# Hermetic tests for scripts/claude-openrouter. bash 3.2-safe.
# Harness adapted for the OpenRouter lane's
# defining behavior: the egress-matrix HARD gate. The real egress matrix
# declares the `openrouter` provider with allow cells for himmel-code +
# handover-state ONLY: an unclassified cwd
# (corpus "unknown") and the vault corpora still REFUSE fail-closed against
# the REAL matrix, while a himmel-code cwd proceeds; the wildcard/fixture
# tests use CLAUDE_OPENROUTER_EGRESS_MATRIX hermetic matrices. The OpenRouter
# credit probe is pointed at a fast-failing loopback (OPENROUTER_API_BASE) so
# the suite stays hermetic + network-free.
# shellcheck disable=SC2015  # && || pattern is intentional for ternary-like behavior
set -u
FAILS=0
HERE="$(cd "$(dirname "$0")" && pwd)"
LAUNCHER="$HERE/claude-openrouter"
REAL_MATRIX="$HERE/guardrails/egress-matrix.json"

t() {
  local name="$1" want="$2"; shift 2
  ( cd "$WORK" && HOME="$FAKEHOME" PATH="$BIN:$PATH" OPENROUTER_API_KEY="${KEY-}" \
      CLAUDE_OPENROUTER_DOTENV_ROOT="$WORK" \
      CLAUDE_OPENROUTER_EGRESS_MATRIX="${MATRIX-$REAL_MATRIX}" \
      CLAUDE_OPENROUTER_CWD="${OR_CWD-}" \
      OPENROUTER_API_BASE="${API_BASE-}" \
      bash "$LAUNCHER" "$@" >"$WORK/out.txt" 2>&1 )
  local got=$?
  if [ "$got" -ne "$want" ]; then
    echo "FAIL: $name (exit $got, want $want)"; cat "$WORK/out.txt"; FAILS=$((FAILS+1))
  else
    echo "ok: $name"
  fi
}

setup() {
  unset OPENROUTER_MODEL OPENROUTER_HAIKU OPENROUTER_SONNET OPENROUTER_OPUS WORKER_SESSION_LANE
  FAKEHOME="$(mktemp -d)"; WORK="$(mktemp -d)"; BIN="$(mktemp -d)"
  MATRIX=""
  API_BASE="http://127.0.0.1:1/api/v1"
  mkdir -p "$FAKEHOME/.claude"
  printf '{"model":"claude-fable-5[1m]","env":{"ANTHROPIC_MODEL":"x","CLAUDE_CODE_AUTO_MODE_SERVER":"1","HIMMEL_INITIATIVE":"1"}}' \
    > "$FAKEHOME/.claude/settings.json"
  printf 'secret' > "$FAKEHOME/.claude/.credentials.json"
  mkdir -p "$FAKEHOME/.claude/plugins/claude-hud"
  printf '{"hud":true}\n' > "$FAKEHOME/.claude/plugins/claude-hud/config.json"
  cat > "$BIN/claude" <<'MOCK'
#!/usr/bin/env bash
# Launch dumps env and records the passthrough argv. A magic --mock-exit-N arg
# makes the mock exit N so exit-code propagation is provable.
env > "${MOCK_ENV_OUT:?}"
printf '%s\n' "$*" >> "${MOCK_ARGV_OUT:?}"
for a in "$@"; do
  case "$a" in --mock-exit-*) exit "${a#--mock-exit-}" ;; esac
done
exit 0
MOCK
  chmod +x "$BIN/claude"
  printf '{"data":{"total_credits":21,"total_usage":1}}' > "$BIN/credits.json"
  printf '{"data":{"limit":null,"limit_remaining":null}}' > "$BIN/key.json"
cat > "$BIN/curl" <<'CURLSTUB'
#!/usr/bin/env bash
cat >/dev/null
for last in "$@"; do :; done
case "$last" in */key) f=key.json ;; *) f=credits.json ;; esac
[ -f "$(dirname "$0")/$f" ] || exit 7
cat "$(dirname "$0")/$f"
CURLSTUB
  chmod +x "$BIN/curl"
  printf '#!/bin/sh\nexit 1\n' > "$BIN/secret-tool"
  chmod +x "$BIN/secret-tool"
  export MOCK_ENV_OUT="$WORK/child-env.txt"
  export MOCK_ARGV_OUT="$WORK/claude-argv.txt"
}

write_allow_matrix() {
  cat > "$1" <<'JSON'
{ "providers": { "openrouter": { "region": "US", "note": "test fixture" } },
  "rules": [ { "corpus": "*", "provider": "openrouter", "purpose": "*", "verdict": "allow", "why": "test" } ],
  "default": "deny" }
JSON
}

write_wildcard_matrix() {
  cat > "$1" <<'JSON'
{ "providers": { "openrouter": { "region": "US", "note": "test fixture" } },
  "rules": [ { "corpus": "*", "provider": "*", "purpose": "*", "verdict": "allow", "why": "wildcard must not authorize openrouter" } ],
  "default": "deny" }
JSON
}

write_other_purpose_matrix() {
  cat > "$1" <<'JSON'
{ "providers": { "openrouter": { "region": "US", "note": "test fixture" } },
  "rules": [ { "corpus": "*", "provider": "openrouter", "purpose": "embedding", "verdict": "allow", "why": "test" } ],
  "default": "deny" }
JSON
}

write_inference_purpose_matrix() {
  cat > "$1" <<'JSON'
{ "providers": { "openrouter": { "region": "US", "note": "test fixture" } },
  "rules": [ { "corpus": "*", "provider": "openrouter", "purpose": "inference", "verdict": "allow", "why": "test" } ],
  "default": "deny" }
JSON
}

write_deny_then_allow_matrix() {
  cat > "$1" <<'JSON'
{ "providers": { "openrouter": { "region": "US", "note": "test fixture" } },
  "rules": [ { "corpus": "*", "provider": "openrouter", "purpose": "*", "verdict": "deny", "why": "earlier deny must win" },
             { "corpus": "*", "provider": "openrouter", "purpose": "*", "verdict": "allow", "why": "later allow must NOT override" } ],
  "default": "deny" }
JSON
}

write_conditional_matrix() {
  cat > "$1" <<'JSON'
{ "providers": { "openrouter": { "region": "US", "note": "test fixture" } },
  "rules": [ { "corpus": "*", "provider": "openrouter", "purpose": "*", "verdict": "conditional", "condition": "a condition this launcher cannot evaluate", "why": "test" } ],
  "default": "deny" }
JSON
}

setup; KEY=""
t "missing key exits 2" 2
[ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: claude launched without key"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"
t "real matrix refuses unclassified cwd fail-closed" 3
grep -q "REFUSED" "$WORK/out.txt" || { echo "FAIL: no REFUSED line"; FAILS=$((FAILS+1)); }
grep -qi "no egress-matrix cell permits" "$WORK/out.txt" || { echo "FAIL: refusal does not name the unpermitted corpus"; FAILS=$((FAILS+1)); }
grep -qi "unknown" "$WORK/out.txt" || { echo "FAIL: refusal does not name the unknown corpus"; FAILS=$((FAILS+1)); }
[ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: claude launched past the egress refusal"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"; OR_CWD="$HERE/.."
t "real matrix allows himmel-code cwd (declared cell)" 0
grep -q "ANTHROPIC_AUTH_TOKEN=or-test-123" "$WORK/child-env.txt" || { echo "FAIL: declared cell did not launch himmel-code"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"
NESTED="$(mktemp -d "$HERE/../.nested-foreign.XXXXXX")" || exit 1
git -C "$NESTED" init -q
OR_CWD="$NESTED"
t "real matrix refuses a foreign repo nested in the checkout" 3
rm -rf "$NESTED"
grep -qi "unknown" "$WORK/out.txt" || { echo "FAIL: nested foreign repo not classified unknown"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"
mkdir -p "$WORK/vault"
SAVED_LVP="${LUNA_VAULT_PATH-}"
LUNA_VAULT_PATH="$WORK/vault"; export LUNA_VAULT_PATH
OR_CWD="$WORK/vault"
t "real matrix denies luna vault cwd (vault DENY)" 3
grep -q "REFUSED" "$WORK/out.txt" || { echo "FAIL: no REFUSED line for luna cwd"; FAILS=$((FAILS+1)); }
[ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: claude launched from a luna vault cwd"; FAILS=$((FAILS+1)); }
if [ -n "$SAVED_LVP" ]; then LUNA_VAULT_PATH="$SAVED_LVP"; export LUNA_VAULT_PATH; else unset LUNA_VAULT_PATH; fi
unset OR_CWD

setup; KEY="or-test-123"
t "egress refusal survives --force" 3 --force
[ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: --force bypassed the egress refusal"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"
write_wildcard_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "wildcard-provider allow still refuses" 3
grep -qi "no egress-matrix cell permits" "$WORK/out.txt" || { echo "FAIL: wildcard refusal message wrong"; FAILS=$((FAILS+1)); }
[ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: wildcard allow let the lane proceed"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "declared cell launches" 0
for pair in \
  "ANTHROPIC_BASE_URL=https://openrouter.ai/api" \
  "ANTHROPIC_AUTH_TOKEN=or-test-123" \
  "ANTHROPIC_MODEL=anthropic/claude-opus-5.6" \
  "ANTHROPIC_DEFAULT_HAIKU_MODEL=anthropic/claude-haiku-5.5" \
  "ANTHROPIC_DEFAULT_SONNET_MODEL=anthropic/claude-sonnet-5.6" \
  "ANTHROPIC_DEFAULT_OPUS_MODEL=anthropic/claude-opus-5.6" \
  "CLAUDE_CODE_AUTO_COMPACT_WINDOW=1000000" \
  "CLAUDE_CONFIG_DIR=$FAKEHOME/.claude-openrouter"; do
  grep -qxF "$pair" "$WORK/child-env.txt" || { echo "FAIL: child env missing $pair"; FAILS=$((FAILS+1)); }
done
grep -qxF "ANTHROPIC_API_KEY=" "$WORK/child-env.txt" || { echo "FAIL: ANTHROPIC_API_KEY not exported empty"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
printf '{"display":{"customLineCommand":"new-path"}}\n' > "$FAKEHOME/.claude/claude-hud.json"
t "seed mirrors the new hud path" 0
[ -f "$FAKEHOME/.claude-openrouter/claude-hud.json" ] || { echo "FAIL: claude-hud.json (new path) not seeded"; FAILS=$((FAILS+1)); }
grep -q "new-path" "$FAKEHOME/.claude-openrouter/claude-hud.json" || { echo "FAIL: seeded claude-hud.json content mismatch"; FAILS=$((FAILS+1)); }
touch -t 202001010000 "$FAKEHOME/.claude-openrouter/.seeded"
printf '{"display":{"customLineCommand":"new-path-updated"}}\n' > "$FAKEHOME/.claude/claude-hud.json"
t "new hud path staleness triggers reseed" 0
grep -q "new-path-updated" "$FAKEHOME/.claude-openrouter/claude-hud.json" || { echo "FAIL: new-path hud change did not trigger reseed"; FAILS=$((FAILS+1)); }
rm -f "$FAKEHOME/.claude/claude-hud.json"
t "deleted new-path hud source mirrors removal" 0
[ ! -f "$FAKEHOME/.claude-openrouter/claude-hud.json" ] || { echo "FAIL: stale claude-hud.json (new path) survived source deletion"; FAILS=$((FAILS+1)); }

[ -f "$FAKEHOME/.claude-openrouter/settings.json" ] || { echo "FAIL: seeded settings.json missing"; FAILS=$((FAILS+1)); }
grep -q "HIMMEL_INITIATIVE" "$FAKEHOME/.claude-openrouter/settings.json" || { echo "FAIL: seeded settings.json unreadable or lost the kept env key (matcher control)"; FAILS=$((FAILS+1)); }
! grep -q "CLAUDE_CODE_AUTO_MODE_SERVER" "$FAKEHOME/.claude-openrouter/settings.json" 2>/dev/null || { echo "FAIL: env.CLAUDE_CODE_AUTO_MODE_SERVER survived the seed"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "model pin is a Claude 1M tier" 0
grep -qE "ANTHROPIC_MODEL=anthropic/claude" "$WORK/child-env.txt" || { echo "FAIL: model is not a Claude slug"; FAILS=$((FAILS+1)); }
grep -qF "CLAUDE_CODE_AUTO_COMPACT_WINDOW=1000000" "$WORK/child-env.txt" || { echo "FAIL: context window is not the 1M tier"; FAILS=$((FAILS+1)); }

grep -qF 'CLAUDE_CODE_EXTRA_BODY={"thinking":{"type":"adaptive"}}' "$WORK/child-env.txt" || { echo "FAIL: child lacks the default thinking EXTRA_BODY"; FAILS=$((FAILS+1)); }
setup; KEY="or-test-123"; export CLAUDE_CODE_EXTRA_BODY='{"thinking":{"type":"adaptive","display":"summarized"}}'
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "caller EXTRA_BODY launches" 0
grep -qF 'CLAUDE_CODE_EXTRA_BODY={"thinking":{"type":"adaptive","display":"summarized"}}' "$WORK/child-env.txt" || { echo "FAIL: caller-set EXTRA_BODY was overwritten"; FAILS=$((FAILS+1)); }
unset CLAUDE_CODE_EXTRA_BODY

setup; KEY="or-test-123"; export OPENROUTER_MODEL="anthropic/claude-sonnet-5"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "model override launches" 0
grep -qF "ANTHROPIC_MODEL=anthropic/claude-sonnet-5" "$WORK/child-env.txt" || { echo "FAIL: OPENROUTER_MODEL override did not reach child"; FAILS=$((FAILS+1)); }
unset OPENROUTER_MODEL

setup; KEY="or-test-123"; export OPENROUTER_ANTHROPIC_BASE_URL="http://127.0.0.1:7777"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "base-url override launches" 0
grep -qF "ANTHROPIC_BASE_URL=http://127.0.0.1:7777" "$WORK/child-env.txt" || { echo "FAIL: base-url override did not reach child"; FAILS=$((FAILS+1)); }
unset OPENROUTER_ANTHROPIC_BASE_URL

setup; KEY="or-test-123"; export ANTHROPIC_API_KEY="sk-ant-ambient-999"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "ambient ANTHROPIC_API_KEY neutralized to empty" 0
grep -qxF "ANTHROPIC_API_KEY=" "$WORK/child-env.txt" || { echo "FAIL: ambient ANTHROPIC_API_KEY not neutralized"; FAILS=$((FAILS+1)); }
unset ANTHROPIC_API_KEY

setup; KEY="or-test-123"
export CLAUDE_JOB_DIR=/nonexistent/jobs/launcher CLAUDE_CODE_MESSAGING_SOCKET=/nonexistent/launcher.sock CLAUDE_CODE_MESSAGING_TOKEN=launcher-token
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "launching session identity dropped" 0
grep -q "^ANTHROPIC_AUTH_TOKEN=or-test-123" "$WORK/child-env.txt" || { echo "FAIL: child env capture missing or unreadable"; FAILS=$((FAILS+1)); }
for _v in CLAUDE_JOB_DIR CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN; do
  ! grep -q "^${_v}=" "$WORK/child-env.txt" || { echo "FAIL: child env still carries $_v"; FAILS=$((FAILS+1)); }
done
unset CLAUDE_JOB_DIR CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN

setup; KEY="or-test-123"
write_other_purpose_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "other-purpose allow still refuses" 3
grep -qi "no egress-matrix cell permits" "$WORK/out.txt" || { echo "FAIL: wrong refusal message for other-purpose cell"; FAILS=$((FAILS+1)); }
grep -qi "purpose" "$WORK/out.txt" || { echo "FAIL: refusal does not name the purpose"; FAILS=$((FAILS+1)); }
[ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: other-purpose allow let the lane proceed"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "purpose-wildcard allow still authorizes" 0
grep -q "ANTHROPIC_AUTH_TOKEN=or-test-123" "$WORK/child-env.txt" || { echo "FAIL: purpose-* cell did not launch"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"
write_inference_purpose_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "inference-purpose allow authorizes" 0
grep -q "ANTHROPIC_AUTH_TOKEN=or-test-123" "$WORK/child-env.txt" || { echo "FAIL: inference-purpose cell did not launch"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"
write_deny_then_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "earlier deny wins over a later permissive row" 3
grep -qi "first matching cell has verdict" "$WORK/out.txt" || { echo "FAIL: refusal does not name the deciding cell"; FAILS=$((FAILS+1)); }
[ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: a later allow overrode an earlier deny"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"
write_conditional_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "conditional cell fails closed" 3
[ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: conditional cell launched unconditionally"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "no key echo" 0
grep -q "or-test-123" "$WORK/out.txt" && { echo "FAIL: key echoed"; FAILS=$((FAILS+1)); }

setup; KEY=""
printf 'OPENROUTER_API_KEY=from-dotenv-456\n' > "$WORK/.env"  # gitleaks:allow
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "key from .env launches" 0
grep -qF "ANTHROPIC_AUTH_TOKEN=from-dotenv-456" "$WORK/child-env.txt" || { echo "FAIL: .env key did not reach child"; FAILS=$((FAILS+1)); }  # gitleaks:allow

setup; KEY=""
printf 'OPENROUTER_API_KEY="quoted-val-789"\n' > "$WORK/.env"  # gitleaks:allow
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "quoted .env key launches" 0
grep -qF "ANTHROPIC_AUTH_TOKEN=quoted-val-789" "$WORK/child-env.txt" || { echo "FAIL: surrounding quotes not stripped from key"; FAILS=$((FAILS+1)); }  # gitleaks:allow

setup; KEY="or-test-123"; touch "$WORK/.salus"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "salus refuses despite declared cell" 3
t "salus refuses despite declared cell + --force" 3 --force

setup; KEY="or-test-123"
mkdir -p "$FAKEHOME/.config/claude-glm"
printf '%s\n' "$WORK" > "$FAKEHOME/.config/claude-glm/phi-roots"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "phi-root refuses despite declared cell + --force" 3 --force

setup; KEY="or-test-123"
mkdir -p "$FAKEHOME/.config/claude-glm"
printf '%s\n' "$WORK" > "$FAKEHOME/.config/claude-glm/egress-denylist"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "denylist refuses under declared cell" 3
t "denylist + --force proceeds under declared cell" 0 --force

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
cat > "$BIN/node" <<'NODESHIM'
#!/usr/bin/env bash
exit 127
NODESHIM
chmod +x "$BIN/node"
( cd "$WORK" && HOME="$FAKEHOME" PATH="$BIN:$PATH" OPENROUTER_API_KEY="$KEY" \
    CLAUDE_OPENROUTER_DOTENV_ROOT="$WORK" CLAUDE_OPENROUTER_EGRESS_MATRIX="$MATRIX" \
    OPENROUTER_API_BASE="$API_BASE" bash "$LAUNCHER" >"$WORK/out.txt" 2>&1 )
t8_rc=$?
if [ "$t8_rc" -eq 0 ]; then echo "FAIL: broken node launched (exit 0)"; cat "$WORK/out.txt"; FAILS=$((FAILS+1)); else echo "ok: broken node fails closed (rc=$t8_rc)"; fi
[ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: launched claude with a broken node"; FAILS=$((FAILS+1)); }
rm -f "$BIN/node"

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
rm -f "$BIN/credits.json"
t "credit UNKNOWN refuses (exit 5)" 5
grep -qi "remaining metered credit: UNKNOWN" "$WORK/out.txt" || { echo "FAIL: no loud UNKNOWN credit line"; FAILS=$((FAILS+1)); }
[ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: launched claude on UNKNOWN balance"; FAILS=$((FAILS+1)); }
printf '{"data":{"total_credits":21,"total_usage":19}}' > "$BIN/credits.json"
t "credit 2.00 below default floor 3 refuses (exit 5)" 5
grep -q "below the floor" "$WORK/out.txt" || { echo "FAIL: no below-floor message"; FAILS=$((FAILS+1)); }
[ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: launched claude below floor"; FAILS=$((FAILS+1)); }
printf '{"data":{"total_credits":21,"total_usage":18}}' > "$BIN/credits.json"
t "credit exactly 3.00 at floor launches" 0
# shellcheck disable=SC2016  # literal $ in the expected text
grep -q 'remaining metered credit: \$3.00' "$WORK/out.txt" || { echo "FAIL: no credit line at floor"; FAILS=$((FAILS+1)); }
OPENROUTER_MIN_CREDIT_USD=5 t "env floor 5 refuses a 3.00 balance" 5
OPENROUTER_MIN_CREDIT_USD=1 t "env floor 1 admits a 3.00 balance" 0
OPENROUTER_MIN_CREDIT_USD=junk t "garbage floor falls back to 3 (3.00 admitted)" 0
printf '{"data":{"total_credits":21,"total_usage":20}}' > "$BIN/credits.json"
OPENROUTER_MIN_CREDIT_USD=junk t "garbage floor falls back to 3 (1.00 refused)" 5

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
printf '{"data":{"limit":10,"limit_remaining":1.5}}' > "$BIN/key.json"
t "key limit_remaining 1.50 below floor refuses (exit 5)" 5
grep -q "key limit_remaining" "$WORK/out.txt" || { echo "FAIL: refusal does not name the key limit"; FAILS=$((FAILS+1)); }
[ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: launched claude with key cap under floor"; FAILS=$((FAILS+1)); }
printf '{"data":{"limit":10,"limit_remaining":0}}' > "$BIN/key.json"
t "key limit exhausted refuses (exit 5)" 5
rm -f "$BIN/key.json"
t "key endpoint unreadable refuses (exit 5)" 5
printf '{"data":{"limit":10,"limit_remaining":9}}' > "$BIN/key.json"
t "key limit_remaining 9.00 admits and is reported" 0
grep -q 'key limit_remaining' "$WORK/out.txt" || { echo "FAIL: key limit not reported"; FAILS=$((FAILS+1)); }
printf '{"data":{"limit":null,"limit_remaining":null}}' > "$BIN/key.json"
t "key with no limit (null) admits" 0
printf '{"data":{"limit":50,"limit_remaining":19.5}}' > "$BIN/key.json"
printf '{"data":{"total_credits":21,"total_usage":1}}' > "$BIN/credits.json"
t "smaller of credit 20.00 and key 19.50 reported" 0
# shellcheck disable=SC2016  # literal $ in the expected text
grep -q 'effective balance \$19.50 (key limit_remaining)' "$WORK/out.txt" || { echo "FAIL: effective balance line missing"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
for bad in null true '""' '"20"'; do
  printf '{"data":{"total_credits":20,"total_usage":%s}}' "$bad" > "$BIN/credits.json"
  t "non-number credit usage $bad refuses" 5
  printf '{"data":{"total_credits":%s,"total_usage":0}}' "$bad" > "$BIN/credits.json"
  t "non-number total credit $bad refuses" 5
 done
printf '{"data":{"total_credits":20,"total_usage":0}}' > "$BIN/credits.json"
for bad in null true '""' '"20"'; do
  printf '{"data":{"limit":10,"limit_remaining":%s}}' "$bad" > "$BIN/key.json"
  t "non-number key remaining $bad refuses" 5
 done
printf '{"data":{"limit":true,"limit_remaining":20}}' > "$BIN/key.json"
t "non-number key limit refuses" 5
printf '{"data":{"limit":null}}' > "$BIN/key.json"
printf '{"data":{"total_credits":3,"total_usage":0.001}}' > "$BIN/credits.json"
t "unrounded credit 2.999 below floor refuses" 5
printf '{"data":{"total_credits":20,"total_usage":0}}' > "$BIN/credits.json"
printf '{"data":{"limit":10,"limit_remaining":2.999}}' > "$BIN/key.json"
t "unrounded key 2.999 below floor refuses" 5
OPENROUTER_MIN_CREDIT_USD=NaN t "non-finite floor falls back to 3" 5
OPENROUTER_MIN_CREDIT_USD=Infinity t "infinite floor falls back to 3" 5

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
OPENROUTER_HAIKU=anthropic/claude-haiku-4.5 t "non-worker Haiku override launches" 0
if grep -qx 'ANTHROPIC_DEFAULT_HAIKU_MODEL_NAME=anthropic/claude-haiku-4.5' "$WORK/child-env.txt"; then
  echo 'ok: non-worker Haiku label identifies its actual override'
else
  echo 'FAIL: non-worker Haiku label names the wrong model'; FAILS=$((FAILS+1))
fi

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
for lane in standalone openrouter; do
  WORKER_SESSION_LANE="$lane" OPENROUTER_MODEL=anthropic/claude-sonnet-5 t "independent tiers ($lane)" 0
  for pair in \
    'ANTHROPIC_MODEL=anthropic/claude-sonnet-5' \
    'ANTHROPIC_DEFAULT_HAIKU_MODEL=anthropic/claude-haiku-5.5' \
    'ANTHROPIC_DEFAULT_SONNET_MODEL=anthropic/claude-sonnet-5.6' \
    'ANTHROPIC_DEFAULT_OPUS_MODEL=anthropic/claude-opus-5.6'; do
    grep -qxF "$pair" "$WORK/child-env.txt" || { echo "FAIL: independent tiers missing $pair"; FAILS=$((FAILS+1)); }
  done
  for tier in HAIKU SONNET OPUS; do
    export "OPENROUTER_$tier=anthropic/claude-sonnet-4.6"
    WORKER_SESSION_LANE="$lane" t "$tier override ($lane)" 0
    grep -qxF "ANTHROPIC_DEFAULT_${tier}_MODEL=anthropic/claude-sonnet-4.6" "$WORK/child-env.txt" || { echo "FAIL: $tier override lost"; FAILS=$((FAILS+1)); }
    grep -qxF "ANTHROPIC_DEFAULT_${tier}_MODEL_NAME=anthropic/claude-sonnet-4.6" "$WORK/child-env.txt" || { echo "FAIL: $tier override label wrong"; FAILS=$((FAILS+1)); }
    for bad in anthropic/claude-not-listed 'anthropic/claude-sonnet-5.5:batch' 'anthropic/claude-sonnet-5.5:extended' ' sonnet' 'Anthropic/claude-sonnet-5.5' 'anthropic/claude-sonnet-5.5;exit'; do
      export "OPENROUTER_$tier=$bad"
      rm -f "$WORK/child-env.txt"
      WORKER_SESSION_LANE="$lane" t "$tier invalid slug ($lane): $bad" 2
      grep -q "unknown or malformed OPENROUTER_$tier" "$WORK/out.txt" || { echo "FAIL: $tier refusal lacks diagnostic"; FAILS=$((FAILS+1)); }
      [ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: invalid tier launched claude"; FAILS=$((FAILS+1)); }
    done
    unset "OPENROUTER_$tier"
  done
done

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "passthrough launch" 0 --reseed -p hello -d
grep -qF -- "-p hello -d" "$WORK/claude-argv.txt" || { echo "FAIL: claude flags not passed verbatim"; FAILS=$((FAILS+1)); }
grep -qF -- "--reseed" "$WORK/claude-argv.txt" && { echo "FAIL: --reseed leaked to claude argv"; FAILS=$((FAILS+1)); }

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "exit code propagates from claude" 7 --mock-exit-7

setup; KEY="or-test-123"
mkdir -p "$FAKEHOME/.claude/commands" "$FAKEHOME/.claude/plugins/marketplaces"
printf 'x' > "$FAKEHOME/.claude/CLAUDE.md"
printf '{}' > "$FAKEHOME/.claude/plugins/installed_plugins.json"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "seed on first launch under declared cell" 0
[ -f "$FAKEHOME/.claude-openrouter/plugins/claude-hud/config.json" ] || { echo "FAIL: claude-hud config not seeded"; FAILS=$((FAILS+1)); }
[ -f "$FAKEHOME/.claude-openrouter/CLAUDE.md" ] || { echo "FAIL: CLAUDE.md not seeded"; FAILS=$((FAILS+1)); }
[ -f "$FAKEHOME/.claude-openrouter/plugins/installed_plugins.json" ] || { echo "FAIL: plugin registry not seeded"; FAILS=$((FAILS+1)); }
[ ! -f "$FAKEHOME/.claude-openrouter/.credentials.json" ] || { echo "FAIL: credentials copied"; FAILS=$((FAILS+1)); }
grep -R "or-test-123" "$FAKEHOME/.claude-openrouter" >/dev/null 2>&1 && { echo "FAIL: key leaked into config dir"; FAILS=$((FAILS+1)); }

pe() {
  local name="$1" want="$2"; shift 2
  ( cd "$WORK" && env -u CLAUDE_CODE_EXTRA_BODY -u CREDENTIALS_DIRECTORY HOME="$FAKEHOME" PATH="${PE_PATH:-$BIN:$PATH}" \
      OPENROUTER_API_KEY="${KEY-}" CLAUDE_OPENROUTER_DOTENV_ROOT="${PE_ROOT:-$WORK}" \
      CLAUDE_OPENROUTER_EGRESS_MATRIX="${MATRIX:-$REAL_MATRIX}" OPENROUTER_API_BASE="$API_BASE" \
      "$@" bash "$LAUNCHER" --print-env >"$WORK/stdout.txt" 2>"$WORK/stderr.txt" )
  local got=$?
  if [ "$got" -ne "$want" ]; then
    echo "FAIL: $name (exit $got, want $want)"; cat "$WORK/stderr.txt"; FAILS=$((FAILS+1))
  else
    echo "ok: $name"
  fi
}
check() { local what="$1"; shift; if "$@"; then echo "ok: $what"; else echo "FAIL: $what"; FAILS=$((FAILS+1)); fi; }
empty_stdout() { check "$1: nothing on stdout" test ! -s "$WORK/stdout.txt"; }
dotfile_sentinel() { printf 'OPENROUTER_API_KEY=sentinel-key-never-read\n' > "$1/.env"; }  # gitleaks:allow

setup; KEY="or-env-only-321"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
ATIME_DIR="$(mktemp -d /dev/shm/or-atime.XXXXXX 2>/dev/null || mktemp -d -t or-atime.XXXXXX)" || exit 1
dotfile_sentinel "$ATIME_DIR"
touch -a -t 200101010000 "$ATIME_DIR/.env"
NOCLAUDE="$(mktemp -d -t or-noclaude.XXXXXX)" || exit 1
cp "$BIN/curl" "$BIN/secret-tool" "$BIN/credits.json" "$BIN/key.json" "$NOCLAUDE/"
for tool in bash env node git awk sed grep cat dirname basename tr head tail mkdir rm cp mv date stat find touch sleep flock uname mktemp chmod sort cut wc ln readlink; do
  found="$(command -v "$tool")" && ln -sf "$found" "$NOCLAUDE/$tool"
done
check "the print-env PATH has no claude" test ! -e "$NOCLAUDE/claude"
PE_ROOT="$ATIME_DIR" PE_PATH="$NOCLAUDE" pe "print-env with an env-only key and no claude on PATH" 0 OPENROUTER_NO_SEED=1
after_run="$(find "$ATIME_DIR/.env" -amin -5)"
cp "$ATIME_DIR/.env" "$WORK/probe.copy"
if [ -n "$(find "$ATIME_DIR/.env" -amin -5)" ]; then
  check "print-env never opened the key file (atime)" test -z "$after_run"
else
  echo "skip: this filesystem records no atime"
fi
rm -rf "$ATIME_DIR"
for line in \
  "ANTHROPIC_BASE_URL=https://openrouter.ai/api" \
  "ANTHROPIC_API_KEY=" \
  "ANTHROPIC_MODEL=anthropic/claude-opus-5.6" \
  "ANTHROPIC_DEFAULT_HAIKU_MODEL=anthropic/claude-haiku-5.5" \
  "ANTHROPIC_DEFAULT_SONNET_MODEL=anthropic/claude-sonnet-5.6" \
  "ANTHROPIC_DEFAULT_OPUS_MODEL=anthropic/claude-opus-5.6" \
  "ANTHROPIC_DEFAULT_OPUS_MODEL_NAME=Opus 5.6 (OpenRouter)" \
  'CLAUDE_CODE_EXTRA_BODY={"thinking":{"type":"adaptive"}}' \
  "CLAUDE_CODE_AUTO_COMPACT_WINDOW=1000000" \
  "CLAUDE_CODE_AUTO_MODE_SERVER=0"; do
  check "print-env prints $line" grep -qxF "$line" "$WORK/stdout.txt"
done
check "print-env prints no key" test -z "$(grep -E 'or-env-only-321|sentinel-key-never-read' "$WORK/stdout.txt" "$WORK/stderr.txt")"
check "print-env prints no path" test -z "$(grep -E '^[A-Z_]+=(/|~)|^CLAUDE_CONFIG_DIR=' "$WORK/stdout.txt")"
check "print-env prints only KEY=value lines" test -z "$(grep -vE '^[A-Z_]+=' "$WORK/stdout.txt")"
check "OPENROUTER_NO_SEED writes no config dir" test ! -e "$FAKEHOME/.claude-openrouter"
pe "print-env with claude on PATH" 0 OPENROUTER_NO_SEED=1
check "print-env does not exec claude" test ! -e "$WORK/child-env.txt"
pe "a reseeding print-env" 0
check "a reseeding print-env leaves the mirror with the read fence" grep -q "openrouter-read-fence.sh" "$FAKEHOME/.claude-openrouter/settings.json"
leftover_tmp() { local f; for f in "$FAKEHOME/.claude-openrouter"/settings.json.tmp.*; do [ -e "$f" ] && return 1; done; return 0; }
check "the mirrored settings are written without a leftover temp file" leftover_tmp
pe_extra() { ( cd "$WORK" && env HOME="$FAKEHOME" PATH="$BIN:$PATH" OPENROUTER_API_KEY="$KEY" bash "$LAUNCHER" --print-env extra >"$WORK/stdout.txt" 2>/dev/null ); [ $? -eq 2 ]; }
check "print-env refuses a trailing argument" pe_extra
check "a refused print-env does not exec claude" test ! -e "$WORK/child-env.txt"
rm -rf "$NOCLAUDE"

setup; KEY=""
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
dotfile_sentinel "$WORK"
pe "print-env refuses without a key in the environment" 2 OPENROUTER_NO_SEED=1; empty_stdout "no key"

setup; KEY="or-test-123"
pe "print-env refuses a denied cwd" 3 OPENROUTER_NO_SEED=1; empty_stdout "denied cwd"

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
pe "print-env refuses an invalid slug" 2 OPENROUTER_NO_SEED=1 OPENROUTER_OPUS=not-a-slug; empty_stdout "invalid slug"
printf '{"data":{"limit":10,"limit_remaining":1}}' > "$BIN/key.json"
pe "print-env refuses a key limit under the floor with ample credit" 5 OPENROUTER_NO_SEED=1; empty_stdout "low key"
rm -f "$BIN/key.json"
pe "print-env refuses an unknown key balance" 5 OPENROUTER_NO_SEED=1; empty_stdout "unknown key balance"

write_catalog() {
  cat > "$1" <<'JSON'
{ "version": 1,
  "models": [
    { "id": "gpt-x", "provider_slugs": { "openrouter": "openai/gpt-x" }, "status": "current", "context_window": 400000 },
    { "id": "gemini-y", "provider_slugs": { "openrouter": "google/gemini-y" }, "status": "current", "context_window": 200000 },
    { "id": "nowindow", "provider_slugs": { "openrouter": "openai/no-window" }, "status": "current" },
    { "id": "gone", "provider_slugs": { "openrouter": "openai/gone" }, "status": "retired", "context_window": 100000 },
    { "id": "claude-sonnet-5-5", "provider_slugs": { "openrouter": "anthropic/claude-sonnet-5.5" }, "status": "current" },
    { "id": "claude-sonnet-5-6", "provider_slugs": { "openrouter": "anthropic/claude-sonnet-5.6" }, "status": "current" },
    { "id": "claude-opus-5-6", "provider_slugs": { "openrouter": "anthropic/claude-opus-5.6" }, "status": "current" },
    { "id": "claude-opus-6", "provider_slugs": { "openrouter": "anthropic/claude-opus-6" }, "status": "current" }
  ] }
JSON
}
has_env() { grep -qxF "$1" "$WORK/child-env.txt"; }
no_env() { ! grep -q "^$1=" "$WORK/child-env.txt"; }

setup; KEY="or-test-123"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
write_catalog "$WORK/catalog.json"; export CLAUDE_OPENROUTER_CATALOG="$WORK/catalog.json"
OPENROUTER_MODEL=openai/gpt-x t "non-Anthropic openai slug launches" 0
check "openai main model reaches the child" has_env "ANTHROPIC_MODEL=openai/gpt-x"
check "window derives from the catalog context_window" has_env "CLAUDE_CODE_AUTO_COMPACT_WINDOW=400000"
for tier in HAIKU SONNET OPUS; do
  check "$tier tier defaults to the non-Anthropic main model" has_env "ANTHROPIC_DEFAULT_${tier}_MODEL=openai/gpt-x"
done
check "no Anthropic thinking extra-body reaches an openai model" no_env CLAUDE_CODE_EXTRA_BODY

OPENROUTER_MODEL=google/gemini-y t "non-Anthropic google slug launches" 0
check "google window derives from the catalog" has_env "CLAUDE_CODE_AUTO_COMPACT_WINDOW=200000"
check "google tiers default to the main model" has_env "ANTHROPIC_DEFAULT_SONNET_MODEL=google/gemini-y"
check "no thinking extra-body reaches a google model" no_env CLAUDE_CODE_EXTRA_BODY

OPENROUTER_MODEL=openai/gpt-x OPENROUTER_SONNET=anthropic/claude-sonnet-5.5 t "an explicit Anthropic tier beside an openai main launches" 0
check "explicit tier is kept" has_env "ANTHROPIC_DEFAULT_SONNET_MODEL=anthropic/claude-sonnet-5.5"
check "unset tiers still follow the main model" has_env "ANTHROPIC_DEFAULT_HAIKU_MODEL=openai/gpt-x"
check "mixed vendors send no thinking extra-body" no_env CLAUDE_CODE_EXTRA_BODY
check "mixed vendors compact at the smallest known window" has_env "CLAUDE_CODE_AUTO_COMPACT_WINDOW=400000"

export CLAUDE_CODE_EXTRA_BODY='{"thinking":{"type":"enabled","budget_tokens":4096}}'
OPENROUTER_MODEL=openai/gpt-x t "caller thinking extra-body with an openai model launches" 0
check "caller thinking extra-body is dropped for openai" no_env CLAUDE_CODE_EXTRA_BODY
grep -q "dropping CLAUDE_CODE_EXTRA_BODY" "$WORK/out.txt" || { echo "FAIL: dropped extra-body not announced"; FAILS=$((FAILS+1)); }
export CLAUDE_CODE_EXTRA_BODY='{"metadata":{"user_id":"x"}}'
OPENROUTER_MODEL=openai/gpt-x t "caller neutral extra-body with an openai model launches" 0
check "caller neutral extra-body passes through" has_env 'CLAUDE_CODE_EXTRA_BODY={"metadata":{"user_id":"x"}}'
unset CLAUDE_CODE_EXTRA_BODY

OPENROUTER_MODEL=anthropic/claude-sonnet-5.5 t "Anthropic main keeps the thinking extra-body" 0
check "Anthropic thinking extra-body default is set" has_env 'CLAUDE_CODE_EXTRA_BODY={"thinking":{"type":"adaptive"}}'
check "Anthropic window stays the 1M lane window" has_env "CLAUDE_CODE_AUTO_COMPACT_WINDOW=1000000"
check "Anthropic subagent tiers keep their own defaults" has_env "ANTHROPIC_DEFAULT_HAIKU_MODEL=anthropic/claude-haiku-5.5"

ADAPTIVE='CLAUDE_CODE_EXTRA_BODY={"thinking":{"type":"adaptive"}}'
for slug in anthropic/claude-opus-5.6 anthropic/claude-sonnet-5.6 anthropic/claude-opus-6; do
  OPENROUTER_MODEL=$slug OPENROUTER_OPUS=anthropic/claude-opus-5.5 t "$slug main launches" 0
  check "$slug gets adaptive thinking, the only type it accepts" has_env "$ADAPTIVE"
done
OPENROUTER_MODEL=anthropic/claude-sonnet-5.5 OPENROUTER_OPUS=anthropic/claude-opus-5.6 t "a 5.6 Opus tier beside 5.5 tiers launches" 0
check "one 5.6 tier moves the whole tier set to adaptive thinking" has_env "$ADAPTIVE"
OPENROUTER_MODEL=anthropic/claude-sonnet-5.5 OPENROUTER_OPUS=anthropic/claude-opus-5.5 OPENROUTER_SONNET=anthropic/claude-sonnet-5.5 t "an all-5.5 tier set launches" 0
check "an all-5.5 tier set keeps the budget thinking body" has_env 'CLAUDE_CODE_EXTRA_BODY={"thinking":{"type":"enabled","budget_tokens":2048}}'

refuses_body() {
  rm -f "$WORK/child-env.txt"
  t "$1" 2
  check "$1: the refusal names the body" grep -q "CLAUDE_CODE_EXTRA_BODY sets" "$WORK/out.txt"
  check "$1: claude did not start" test ! -e "$WORK/child-env.txt"
}
for body in '{"thinking":{"type":"disabled"}}' '{"thinking":{"type":"enabled","budget_tokens":4096}}' \
  '{"thinking":{"type":"between_tools"}}' '{"thinking":{"type":"adaptive","budget_tokens":2048}}' '{"temperature":0}' '{"top_p":0.9}' '{"top_k":5}' '{"tool_choice":{"type":"any"}}'; do
  for slug in anthropic/claude-opus-5.6 anthropic/claude-sonnet-5.6; do
    CLAUDE_CODE_EXTRA_BODY=$body OPENROUTER_MODEL=$slug OPENROUTER_OPUS=anthropic/claude-opus-5.5 refuses_body "caller $body with $slug refuses"
  done
done
CLAUDE_CODE_EXTRA_BODY='{"thinking":{"type":"disabled"}}' OPENROUTER_MODEL=anthropic/claude-sonnet-5.5 OPENROUTER_OPUS=anthropic/claude-opus-5.5 OPENROUTER_SONNET=anthropic/claude-sonnet-5.6 refuses_body "a disabled-thinking body refuses when only a tier is 5.6"
CLAUDE_CODE_EXTRA_BODY='{"temperature":0}' OPENROUTER_MODEL=openai/gpt-x OPENROUTER_SONNET=anthropic/claude-sonnet-5.6 refuses_body "a sampling body refuses for a 5.6 tier beside an openai main"
CLAUDE_CODE_EXTRA_BODY='{"thinking":{"type":"disabled"}}' OPENROUTER_MODEL=openai/gpt-x OPENROUTER_SONNET=anthropic/claude-sonnet-5.6 refuses_body "a disabled-thinking body refuses, not drops, for a 5.6 tier beside an openai main"
CLAUDE_CODE_EXTRA_BODY='{"temperature":0}' OPENROUTER_MODEL=openai/gpt-x t "a sampling body still launches for an all-openai tier set" 0
check "the sampling body reaches an all-openai tier set" has_env 'CLAUDE_CODE_EXTRA_BODY={"temperature":0}'
CLAUDE_CODE_EXTRA_BODY='{"thinking":{"type":"adaptive","display":"summarized"}}' OPENROUTER_MODEL=anthropic/claude-opus-5.6 t "caller adaptive body with a 5.6 model launches" 0
check "caller adaptive body passes through unchanged" has_env 'CLAUDE_CODE_EXTRA_BODY={"thinking":{"type":"adaptive","display":"summarized"}}'
CLAUDE_CODE_EXTRA_BODY='{"metadata":{"user_id":"x"}}' OPENROUTER_MODEL=anthropic/claude-sonnet-5.6 t "caller neutral body with a 5.6 model launches" 0
check "caller neutral body passes through with a 5.6 model" has_env 'CLAUDE_CODE_EXTRA_BODY={"metadata":{"user_id":"x"}}'
CLAUDE_CODE_EXTRA_BODY='{"thinking":{"type":"disabled"}}' OPENROUTER_MODEL=anthropic/claude-sonnet-5.5 OPENROUTER_OPUS=anthropic/claude-opus-5.5 OPENROUTER_SONNET=anthropic/claude-sonnet-5.5 t "caller disabled body with a 5.5 tier set still launches" 0
check "caller disabled body passes through for 5.5" has_env 'CLAUDE_CODE_EXTRA_BODY={"thinking":{"type":"disabled"}}'

OPENROUTER_MODEL=anthropic/claude-sonnet-5.5 OPENROUTER_HAIKU=openai/gpt-x t "an openai tier under an Anthropic main launches" 0
check "an openai tier switches the thinking extra-body off" no_env CLAUDE_CODE_EXTRA_BODY

for bad in openai/not-listed 'openai/gpt-x:batch' 'anthropic/claude-sonnet-5.5:batch' 'openai/gone' 'OpenAI/gpt-x' 'gpt-x' 'openai/' '/gpt-x'; do
  for var in OPENROUTER_MODEL OPENROUTER_HAIKU OPENROUTER_SONNET OPENROUTER_OPUS; do
    rm -f "$WORK/child-env.txt"
    export "$var=$bad"
    t "$var refuses $bad (exit 2)" 2
    unset "$var"
    grep -q "unknown or malformed $var slug" "$WORK/out.txt" || { echo "FAIL: $var $bad refusal lacks the diagnostic"; FAILS=$((FAILS+1)); }
    [ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: $var $bad launched claude"; FAILS=$((FAILS+1)); }
  done
done
OPENROUTER_MODEL=openai/no-window t "a non-Anthropic slug without a context_window refuses" 2
grep -q "no context_window" "$WORK/out.txt" || { echo "FAIL: missing context_window not named"; FAILS=$((FAILS+1)); }

OPENROUTER_MODEL=openai/gpt-x OPENROUTER_CONTEXT_WINDOW=123456 t "context window env override launches" 0
check "env override wins over the catalog window" has_env "CLAUDE_CODE_AUTO_COMPACT_WINDOW=123456"
OPENROUTER_MODEL=openai/gpt-x OPENROUTER_CONTEXT_WINDOW=lots t "non-numeric context window refuses" 2

mkdir -p "$FAKEHOME/.himmel"
printf '{"openrouter":{"models":[{"slug":"mistral/m-1","context_window":128000},"mistral/m-2"]}}' > "$FAKEHOME/.himmel/config.json"
OPENROUTER_MODEL=mistral/m-1 t "a slug listed in the himmel config launches" 0
check "config context_window feeds the compact window" has_env "CLAUDE_CODE_AUTO_COMPACT_WINDOW=128000"
OPENROUTER_MODEL=mistral/m-2 t "a config slug without a window refuses" 2
printf '{not json' > "$FAKEHOME/.himmel/config.json"
OPENROUTER_MODEL=openai/gpt-x t "an unreadable himmel config refuses fail-closed" 2
rm -rf "$FAKEHOME/.himmel"
printf '{not json' > "$WORK/bad-catalog.json"
CLAUDE_OPENROUTER_CATALOG="$WORK/bad-catalog.json" t "an unreadable model catalog refuses fail-closed" 2
printf '{not json' > "$WORK/bad-lanes.json"
CLAUDE_OPENROUTER_LANES="$WORK/bad-lanes.json" t "an unreadable lane registry refuses fail-closed" 2

pe "print-env shows the derived window and no thinking for openai" 0 OPENROUTER_NO_SEED=1 OPENROUTER_MODEL=openai/no-window OPENROUTER_CONTEXT_WINDOW=64000
check "print-env prints the override window" grep -qxF "CLAUDE_CODE_AUTO_COMPACT_WINDOW=64000" "$WORK/stdout.txt"
check "print-env prints no extra-body line for openai" test -z "$(grep '^CLAUDE_CODE_EXTRA_BODY=' "$WORK/stdout.txt")"
unset CLAUDE_OPENROUTER_CATALOG

fence_entries() { node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")); console.log((j.hooks&&j.hooks.PreToolUse||[]).filter(e=>JSON.stringify(e).includes("openrouter-read-fence.sh")).length)' "$SETTINGS"; }
setup; KEY="or-test-123"; SETTINGS="$FAKEHOME/.claude-openrouter/settings.json"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "first launch seeds the read fence" 0
check "settings.json carries the fence command" grep -q "openrouter-read-fence.sh" "$SETTINGS"
check "settings.json keeps the unrelated env key" grep -q "HIMMEL_INITIATIVE" "$SETTINGS"
check "exactly one fence entry after the first launch" test "$(fence_entries)" = 1
before="$(cksum < "$SETTINGS")" # read-sink-ok: test-owned scratch settings file
t "second launch" 0
check "a repeat launch leaves settings.json byte-identical" test "$before" = "$(cksum < "$SETTINGS")" # read-sink-ok: test-owned scratch settings file
t "third launch with --reseed" 0 --reseed
check "exactly one fence entry after reseeding" test "$(fence_entries)" = 1
check "reseeding converges on the same settings.json" test "$before" = "$(cksum < "$SETTINGS")" # read-sink-ok: test-owned scratch settings file

printf '{"disableAllHooks":true,"env":{"KEEP_ME":"1"},"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo user-hook"}]}],"Stop":[{"hooks":[{"type":"command","command":"echo stop"}]}]}}' > "$SETTINGS"
t "launch over a user settings.json" 0
check "the user's own PreToolUse hook survives" grep -q "echo user-hook" "$SETTINGS"
check "the user's other hook events survive" grep -q "echo stop" "$SETTINGS"
check "the user's env survives" grep -q "KEEP_ME" "$SETTINGS"
check "disableAllHooks is cleared" test -z "$(grep disableAllHooks "$SETTINGS")"
check "the fence is the first PreToolUse entry" test "$(node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")); console.log(JSON.stringify(j.hooks.PreToolUse[0]).includes("openrouter-read-fence.sh"))' "$SETTINGS")" = true
check "still one fence entry" test "$(fence_entries)" = 1

printf '%s' '{"hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"bash \u0027/old/guardrails/openrouter-read-fence.sh\u0027"},{"type":"command","command":"echo sibling-hook"},{"type":"command","command":"echo audit openrouter-read-fence.sh"},{"type":"command","command":"bash \u0027/opt/pre.sh\u0027 \u0026\u0026 bash \u0027/r/guardrails/openrouter-read-fence.sh\u0027"}]}]}}' > "$SETTINGS"
t "launch over a matcher group that shares the fence with a user hook" 0
check "the sibling hook in a shared matcher group survives" grep -q "echo sibling-hook" "$SETTINGS"
check "a sibling hook that only names the script survives" grep -q "echo audit openrouter-read-fence.sh" "$SETTINGS"
check "a chained user hook that ends in the script path survives" grep -q "/opt/pre.sh" "$SETTINGS"
check "the stale managed fence command is gone" test -z "$(grep -F "/old/guardrails/" "$SETTINGS")"

printf '{broken' > "$SETTINGS"
rm -f "$WORK/child-env.txt"
t "an unparseable settings.json refuses the launch (exit 4)" 4
[ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: launched past an unseedable fence"; FAILS=$((FAILS+1)); }
rm -f "$SETTINGS"

setup; KEY="or-test-123"; SETTINGS="$FAKEHOME/.claude-openrouter/settings.json"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
OPENROUTER_NO_SEED=1 t "OPENROUTER_NO_SEED still seeds the fence" 0
check "no-seed launch still carries the fence" grep -q "openrouter-read-fence.sh" "$SETTINGS"
rm -f "$FAKEHOME/.claude-openrouter/.claude.json"
WORKER_SESSION_LANE=openrouter OPENROUTER_NO_SEED=1 t "OPENROUTER_NO_SEED in the worker lane launches" 0
check "no-seed worker launch writes no trust seed" test ! -e "$FAKEHOME/.claude-openrouter/.claude.json"

FENCE_CMD="$(node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")); console.log(j.hooks.PreToolUse[0].hooks[0].command)' "$SETTINGS")"
mkdir -p "$WORK/luna/.obsidian" "$WORK/luna/Personal" "$WORK/luna/handovers" "$WORK/code"
fenced() { printf '%s' "$1" | ( cd "$WORK/code" && HOME="$FAKEHOME" LUNA_VAULT_PATH="$WORK/luna" bash -c "$FENCE_CMD" >/dev/null 2>&1 ); }
fenced "{\"tool_name\":\"Read\",\"cwd\":\"$WORK/code\",\"tool_input\":{\"file_path\":\"$WORK/luna/Personal/x.md\"}}"; rc=$?
check "the seeded fence command denies a private vault read" test "$rc" -eq 2
fenced "{\"tool_name\":\"Read\",\"cwd\":\"$WORK/code\",\"tool_input\":{\"file_path\":\"$WORK/luna/handovers/h.md\"}}"; rc=$?
check "the seeded fence command allows handovers" test "$rc" -eq 0
fenced '{broken'; rc=$?
check "the seeded fence command fails closed on malformed input" test "$rc" -eq 2

MOVED_CMD="${FENCE_CMD//openrouter-read-fence.sh/gone-fence.sh}"
printf '{}' | ( cd "$WORK/code" && HOME="$FAKEHOME" bash -c "$MOVED_CMD" >/dev/null 2>&1 ); rc=$?
check "a moved fence script denies (exit 2) instead of failing open" test "$rc" -eq 2

setup; KEY="or-test-123"; SETTINGS="$FAKEHOME/.claude-openrouter/settings.json"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
t "first launch seeds the mirror and the fence" 0
check "the first launch left the fence in settings.json" grep -q "openrouter-read-fence.sh" "$SETTINGS"
node -e 'const fs=require("fs"),p=process.argv[1],j=JSON.parse(fs.readFileSync(p,"utf8")); j.userEdit="keep-me"; j.hooks.PreToolUse=j.hooks.PreToolUse.slice(1); fs.writeFileSync(p,JSON.stringify(j,null,2))' "$SETTINGS"
CLAUDE_LANE_AUTO_RESEED=0 t "a launch under CLAUDE_LANE_AUTO_RESEED=0 re-injects the fence" 0
check "the settings edit survives the injection" grep -q "keep-me" "$SETTINGS"
check "the fence is back after the injection" grep -q "openrouter-read-fence.sh" "$SETTINGS"
check "still exactly one fence entry" test "$(fence_entries)" = 1

node -e 'const fs=require("fs"),p=process.argv[1],j=JSON.parse(fs.readFileSync(p,"utf8")); j.hooks.PreToolUse=[]; fs.writeFileSync(p,JSON.stringify(j,null,2))' "$SETTINGS"
mkdir "$FAKEHOME/.claude-openrouter.seed-lock" && printf '%s\n%s\n' "$$" "held-by-the-test" > "$FAKEHOME/.claude-openrouter.seed-lock/owner"
rm -f "$WORK/child-env.txt"
CLAUDE_LANE_AUTO_RESEED=0 CLAUDE_LANE_SEED_LOCK_TIMEOUT=1 t "a held seed lock stops the fence injection (exit 4)" 4
check "no fence was written while another launch held the lock" test "$(fence_entries)" = 0
[ ! -f "$WORK/child-env.txt" ] || { echo "FAIL: launched past a held seed lock"; FAILS=$((FAILS+1)); }
rm -rf "$FAKEHOME/.claude-openrouter.seed-lock"
CLAUDE_LANE_AUTO_RESEED=0 t "the launch proceeds once the lock is free" 0
check "the fence is written once the lock is free" test "$(fence_entries)" = 1
check "the seed lock is released after the launch" test ! -e "$FAKEHOME/.claude-openrouter.seed-lock"

setup; KEY="or-test-123"; SETTINGS="$FAKEHOME/.claude-openrouter/settings.json"
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
rm -f "$FAKEHOME/.claude/settings.json"
pe "a reseeding print-env with no source settings.json" 0
check "a reseed with no source settings.json still writes the read fence" grep -q "openrouter-read-fence.sh" "$SETTINGS"
rm -f "$FAKEHOME/.claude-openrouter/.seeded" "$SETTINGS"
t "a reseeding launch with no source settings.json" 0
check "a launch with no source settings.json carries the read fence" grep -q "openrouter-read-fence.sh" "$SETTINGS"

setup; KEY="or-test-123"
export HIMMEL_POLICY_FOLLOWS_HOME=1
write_allow_matrix "$WORK/matrix.json"; MATRIX="$WORK/matrix.json"
rm -f "$BIN/curl"
STUB_LOG="$WORK/stub-requests.log"; : > "$STUB_LOG"
node -e '
const [log, portFile] = process.argv.slice(1), fs = require("fs");
require("http").createServer((q, r) => { fs.appendFileSync(log, q.method + " " + q.url + "\n");
  r.end(JSON.stringify({ data: q.url.endsWith("/key") ? { limit: null } : { total_credits: 21, total_usage: 1 } })); })
  .listen(0, "127.0.0.1", function () { fs.writeFileSync(portFile, String(this.address().port)); });
' "$STUB_LOG" "$WORK/stub-port" &
STUB_PID=$!
trap 'kill "$STUB_PID" 2>/dev/null' EXIT
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do [ -s "$WORK/stub-port" ] && break; sleep 0.2; done
API_BASE="http://127.0.0.1:$(cat "$WORK/stub-port")/api/v1"
mkdir -p "$FAKEHOME/.himmel" "$WORK/chart/sub" "$WORK/code"; : > "$WORK/chart/.salus"
SALUS_DIR="$WORK/chart/sub"
blocklist() {
  local egress=""
  [ -z "$1" ] || egress=",\"egress\":{\"openrouter_salus_blocked\":$1}"
  printf '{"openrouter":{"models":[{"slug":"deepseek/ds-1","context_window":128000},{"slug":"qwen/q-1","context_window":128000},{"slug":"qwen/q-2","context_window":128000}]}%s}' "$egress" > "$FAKEHOME/.himmel/config.json"
}
reviews() { rm -f "$WORK/child-env.txt"; : > "$STUB_LOG"; OR_CWD="$1"; }
refused_before_send() {
  check "$1: the refusal names the blocklist" grep -q "$2" "$WORK/out.txt"
  check "$1: no request reached the stub" test ! -s "$STUB_LOG"
  check "$1: claude did not start" test ! -e "$WORK/child-env.txt"
}

blocklist '["DeepSeek","qwen/q-1"]'
reviews "$WORK/code"
OPENROUTER_MODEL=deepseek/ds-1 t "a blocked vendor still launches for content that is not salus" 0
check "stub control: that launch reached the stub endpoint" grep -q "GET /api/v1/credits" "$STUB_LOG"
reviews "$SALUS_DIR"
t "an allowed vendor launches for salus under a matrix that opens it" 0
check "the allowed salus launch reached the stub endpoint" grep -q "GET /api/v1/credits" "$STUB_LOG"
for var in OPENROUTER_MODEL OPENROUTER_HAIKU OPENROUTER_SONNET OPENROUTER_OPUS; do
  reviews "$SALUS_DIR"; export "$var=deepseek/ds-1"
  t "salus refuses a blocked vendor in $var (exit 3)" 3
  unset "$var"
  refused_before_send "$var vendor" "$var \"deepseek/ds-1\" is blocked for salus"
  reviews "$SALUS_DIR"; export "$var=qwen/q-1"
  t "salus refuses a blocked full model name in $var (exit 3)" 3
  unset "$var"
  refused_before_send "$var full name" "$var \"qwen/q-1\" is blocked for salus"
done
reviews "$SALUS_DIR"
OPENROUTER_MODEL=qwen/q-2 t "a full-name entry leaves the vendor's other models open for salus" 0
reviews "$SALUS_DIR"
t "salus refuses a blocked vendor in --model (exit 3)" 3 --model deepseek/ds-1
refused_before_send "--model" 'model "deepseek/ds-1" is blocked for salus'
reviews "$SALUS_DIR"
t "salus refuses a blocked vendor in --fallback-model= (exit 3)" 3 --fallback-model=sonnet,deepseek/ds-1
refused_before_send "--fallback-model" 'model "deepseek/ds-1" is blocked for salus'
TREE_OUTSIDE_GIT="$WORK/copied/scripts"; mkdir -p "$TREE_OUTSIDE_GIT"
for e in "$HERE"/*; do
  case "${e##*/}" in lib|claude-openrouter) cp -R "$e" "$TREE_OUTSIDE_GIT/" ;; *) ln -s "$e" "$TREE_OUTSIDE_GIT/" ;; esac
done
reviews "$SALUS_DIR"
LAUNCHER="$TREE_OUTSIDE_GIT/claude-openrouter" CLAUDE_CODE_SUBAGENT_MODEL=deepseek/ds-1 t "salus refuses a blocked subagent model (exit 3)" 3
refused_before_send "subagent model" 'CLAUDE_CODE_SUBAGENT_MODEL "deepseek/ds-1" is blocked for salus'
reviews "$SALUS_DIR"
LAUNCHER="$TREE_OUTSIDE_GIT/claude-openrouter" CLAUDE_CODE_SUBAGENT_MODEL=qwen/q-2 t "an allowed subagent model launches for salus" 0
check "subagent model: the session marker did not switch the launcher to the account home" test "$(grep -c "HIMMEL_POLICY_FOLLOWS_HOME refused" "$WORK/out.txt")" = 0
reviews "$SALUS_DIR"
t "a tier alias in --model launches for salus" 0 --model 'opus[1m]'
mkdir -p "$FAKEHOME/.config/claude-glm"; printf '%s\n' "$WORK/code" > "$FAKEHOME/.config/claude-glm/phi-roots"
reviews "$WORK/code"
OPENROUTER_MODEL=deepseek/ds-1 t "a phi-roots entry counts as salus content (exit 3)" 3
refused_before_send "phi-roots" "is blocked for salus"
rm -rf "$FAKEHOME/.config/claude-glm"

for list in '[]' ''; do
  blocklist "$list"; reviews "$SALUS_DIR"
  OPENROUTER_MODEL=deepseek/ds-1 t "a blocklist of '${list:-<unset>}' blocks nothing by model" 0
done
for list in '"deepseek"' 'null' '{}' '[7]' '[""]' '["deep seek"]' '["deepseek/"]' '["deepseek", null]'; do
  blocklist "$list"; reviews "$SALUS_DIR"
  t "a malformed blocklist $list refuses salus (exit 3)" 3
  refused_before_send "malformed $list" "blocklist cannot be read"
done
reviews "$WORK/code"
t "a malformed blocklist does not touch content that is not salus" 0
printf '{not json' > "$FAKEHOME/.himmel/config.json"; reviews "$SALUS_DIR"
t "a config that is not JSON refuses salus" 2
check "a config that is not JSON: no request reached the stub" test ! -s "$STUB_LOG"
blocklist '["deepseek"]'; : > "$WORK/.salus"; reviews "$WORK"
t "the PHI refusal still stands for an allowed model" 3
check "the PHI refusal is the reason, not the blocklist" grep -q "PHI-marked" "$WORK/out.txt"
unset OR_CWD HIMMEL_POLICY_FOLLOWS_HOME

echo; [ "$FAILS" -eq 0 ] && echo "ALL PASS" || { echo "$FAILS failure(s)"; exit 1; }
