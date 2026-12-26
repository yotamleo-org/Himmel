#!/usr/bin/env bash
# shellcheck disable=SC2034 # CAF_* globals configure sourced filter calls.
# Hermetic tests for codex-arg-filter.sh. The filter cases are
# cross-checked against test-dispatch-codex-exec.sh — the exec lane's
# messages must stay byte-identical (that suite is the extraction proof);
# THIS suite pins the lib's own contract + the caller-supplied parameterization.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$SCRIPT_DIR/codex-arg-filter.sh"

fails=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1" >&2; fails=$((fails + 1)); }

run_filter() {
  (
    # shellcheck disable=SC1090
    . "$LIB"
    CAF_ACCEPT_CONTEXT_TIER="${TIER_OK:-1}"
    if codex_filter_passthrough_args "$@" 2>"$TMP/err"; then
      echo "rc=0"
      echo "model=$CAF_HAVE_MODEL sandbox=$CAF_HAVE_SANDBOX effort=$CAF_REASONING_EFFORT tier=$CAF_CONTEXT_TIER window=$CAF_CONTEXT_WINDOW"
      if [ "${#CAF_NEW_ARGS[@]}" -gt 0 ]; then printf 'arg:%s\n' "${CAF_NEW_ARGS[@]}"; fi
    else
      echo "rc=1"
    fi
  )
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "test: clean prompt words pass through"
OUT="$(run_filter "do" the task --json)"
case "$OUT" in *"rc=0"*) pass "clean args accepted";; *) fail "clean args refused: $OUT";; esac
case "$OUT" in *"arg:do"*"arg:--json"*) pass "args preserved in order";; *) fail "args mangled: $OUT";; esac

echo "test: resume refused"
OUT="$(run_filter resume --all)"
case "$OUT" in *"rc=1"*) pass "resume refused";; *) fail "resume allowed";; esac
grep -q "the lane dispatches fresh runs only" "$TMP/err" || fail "resume message missing"

echo "test: --background refused"
OUT="$(run_filter --background hi)"
case "$OUT" in *"rc=1"*) pass "--background refused";; *) fail "--background allowed";; esac

echo "test: -c/--config refused"
OUT="$(run_filter -c model_reasoning_effort=high hi)"
case "$OUT" in *"rc=1"*) pass "-c refused";; *) fail "-c allowed";; esac

echo "test: danger-full-access refused (two-token form)"
OUT="$(run_filter --sandbox danger-full-access hi)"
case "$OUT" in *"rc=1"*) pass "danger sandbox refused";; *) fail "danger sandbox allowed";; esac

echo "test: --model detected"
OUT="$(run_filter --model gpt-5.5-codex hi)"
case "$OUT" in *"model=1"*) pass "model detected";; *) fail "model not detected: $OUT";; esac

echo "test: --context-tier validated + stripped, unstated = no window"
OUT="$(run_filter hi)"
case "$OUT" in *"tier= window="$'\n'*) pass "unstated tier = no tier, no window";; *) fail "default tier: $OUT";; esac
OUT="$(run_filter --context-tier 353k hi)"
case "$OUT" in *"tier=353k window=353000"*) pass "two-word tier";; *) fail "two-word tier: $OUT";; esac
case "$OUT" in *"arg:--context-tier"*|*"arg:353k"*) fail "tier flag leaked into args";; *) pass "tier flag stripped";; esac
OUT="$(run_filter --context-tier=900k hi)"
case "$OUT" in *"tier=900k window=900000"*) pass "equals-form tier";; *) fail "equals tier: $OUT";; esac
OUT="$(run_filter --context-tier 1m hi)"
case "$OUT" in *"rc=1"*) pass "bad tier refused";; *) fail "bad tier accepted";; esac
grep -q -- '--context-tier must be one of 272k|353k|900k (got "1m")' "$TMP/err" || fail "bad-tier message missing"
OUT="$(run_filter hi --context-tier)"
case "$OUT" in *"rc=1"*) pass "trailing bare --context-tier refused";; *) fail "trailing tier accepted";; esac
OUT="$(TIER_OK=0 run_filter --context-tier 353k hi)"
case "$OUT" in *"rc=1"*) pass "tier flag refused when the caller does not opt in";; *) fail "tier flag accepted without opt-in: $OUT";; esac
OUT="$(TIER_OK=0 run_filter --context-tier=353k hi)"
case "$OUT" in *"rc=1"*) pass "equals-form tier refused without opt-in";; *) fail "equals tier accepted without opt-in: $OUT";; esac

echo "test: --reasoning-effort validated + stripped"
OUT="$(run_filter --reasoning-effort xhigh "do" it)"
case "$OUT" in *"effort=xhigh"*) pass "effort captured";; *) fail "effort not captured: $OUT";; esac
case "$OUT" in *"arg:--reasoning-effort"*) fail "effort flag leaked into args";; *) pass "effort flag stripped";; esac

echo "test: bad --reasoning-effort refused"
OUT="$(run_filter --reasoning-effort turbo hi)"
case "$OUT" in *"rc=1"*) pass "bad effort refused";; *) fail "bad effort allowed";; esac

echo "test: trailing bare --reasoning-effort refused"
OUT="$(run_filter hi --reasoning-effort)"
case "$OUT" in *"rc=1"*) pass "trailing effort refused";; *) fail "trailing effort allowed";; esac

echo "test: unknown dash flag hits the allow-list catch-all"
OUT="$(run_filter --frobnicate hi)"
case "$OUT" in *"rc=1"*) pass "catch-all refused";; *) fail "catch-all allowed";; esac

echo "test: message parameterization (caller-supplied hints)"
(
  # shellcheck disable=SC1090
  . "$LIB"
  CAF_SELF_NAME="dispatch-example.sh"
  CAF_SCOPE_NOUN="clone"
  CAF_CONTAINER_FLAG="--clone"
  CAF_ADDDIR_HINT="the containment check covers only the dispatched clone"
  codex_filter_passthrough_args --cd /tmp hi 2>"$TMP/err2"
) || true
if grep -q "^dispatch-example.sh: workspace-redirect flag '--cd' refused - the wrapper owns the clone (pass it via --clone)$" "$TMP/err2"; then
  pass "parameterized redirect message"
else
  fail "parameterized redirect message wrong: $(cat "$TMP/err2")"
fi

echo "test: default messages are the exec lane's exact text"
(
  # shellcheck disable=SC1090
  . "$LIB"
  codex_filter_passthrough_args --add-dir /x hi 2>"$TMP/err3"
) || true
if grep -q "^dispatch-codex-exec.sh: --add-dir refused - the ACL preflight covers only the dispatched worktree$" "$TMP/err3"; then
  pass "default add-dir message byte-identical"
else
  fail "default add-dir message drifted: $(cat "$TMP/err3")"
fi

echo "test: codex_unsafe_bypass_flag closed set, and the filter refuses every member"
# shellcheck disable=SC1090
. "$LIB"
for f in "--yolo" "--dangerously-bypass-approvals-and-sandbox" "--sandbox=danger-full-access" "-s=danger-full-access" "-sdanger-full-access" \
         "--sandbox danger-full-access" "-s danger-full-access" "--dangerously-bypass-hook-trust" "--ignore-rules" \
         "-c sandbox_mode=danger-full-access" "-ca=b" "--config a=b" "--config=a=b" "-p wide" "-pwide" "--profile wide" "--profile=wide" \
         "--enable x" "--enable=x" "--disable hooks" "--disable=hooks" "--add-dir /etc" "--add-dir=/etc"; do
  # shellcheck disable=SC2086 # each entry is a space-separated argv
  if codex_unsafe_bypass_flag exec $f hi; then pass "unsafe: $f"; else fail "not flagged: $f"; fi
  # shellcheck disable=SC2086
  OUT="$(run_filter $f hi)"
  case "$OUT" in *"rc=1"*) : ;; *) fail "filter accepts an unsafe flag: $f" ;; esac
done
for f in "--sandbox workspace-write" "-s read-only" "-C /x" "--model m" "--skip-git-repo-check" "--json" "danger-full-access"; do
  # shellcheck disable=SC2086
  if codex_unsafe_bypass_flag exec $f hi; then fail "false positive: $f"; else pass "safe: $f"; fi
done

echo
if [ "$fails" -gt 0 ]; then echo "$fails failure(s)" >&2; exit 1; fi
echo "all tests passed"
