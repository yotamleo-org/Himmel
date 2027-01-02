#!/usr/bin/env bash
# Hermetic tests for dispatch-codex-exec.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCH="$SCRIPT_DIR/dispatch-codex-exec.sh"
LOCK_LIB="$SCRIPT_DIR/../lib/shared-branch-lock.sh"
CRITIC_MODEL="$(node -e 'process.stdout.write(require(process.argv[1]).panel.find(x => x.slug === "codex").model)' "$SCRIPT_DIR/../handover/critics.json")"
CRITIC_EFFORT="$(node -e 'process.stdout.write(require(process.argv[1]).panel.find(x => x.slug === "codex").effort)' "$SCRIPT_DIR/../handover/critics.json")"
unset CODEX_CRITICS_FILE

fails=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1" >&2; fails=$((fails + 1)); }
assert_rc() {
  if [ "$RC" -eq "$1" ]; then pass "$2"; else fail "$3"; fi
}

# shellcheck source=scripts/lib/canon-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/canon-path.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/dispatch-codex-exec.XXXXXX")" || exit 1
F3_STUB_PIDS=""
_suite_cleanup() {
  local _p
  for _p in $F3_STUB_PIDS; do
    [ "$(ps -o comm= -p "$_p" 2>/dev/null)" = "sleep" ] || continue
    kill -KILL "$_p" 2>/dev/null || true
  done
  rm -rf "$TMP"
}
trap _suite_cleanup EXIT
CANON_TMP="$(canon_path "$TMP")" || { echo "setup: canon_path failed for the fixture root" >&2; exit 1; }
TMP="$CANON_TMP"

WT="$TMP/.claude/worktrees/wt"
mkdir -p "$WT"
LOG="$TMP/calls.log"
JOBS_DIR="$TMP/jobs-dir"
mkdir -p "$JOBS_DIR"

CODEX_STUB="$TMP/codex-stub"
cat > "$CODEX_STUB" <<EOF
#!/usr/bin/env bash
echo "codex" >> "$LOG"
printf '%s\n' "\$*" > "$TMP/codex.args"
pwd > "$TMP/codex.cwd"
printf '%s\n' "\${HIMMEL_CODEX_DISPATCH-unset}" > "$TMP/codex.marker"
exit 0
EOF
chmod +x "$CODEX_STUB"

REAP_STUB="$TMP/reap-stub.sh"
cat > "$REAP_STUB" <<EOF
#!/usr/bin/env bash
echo "reap" >> "$LOG"
printf '%s\n' "\$*" > "$TMP/reap.args"
exit 0
EOF
chmod +x "$REAP_STUB"

LEDGER="$TMP/flow-runs.jsonl"

run_dispatch() {
  rm -f "$TMP/codex.marker"
  set +e
  OUT="$(CODEX_BIN="$CODEX_STUB" SBL_HELPER="$LOCK_LIB" \
      CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
      HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" \
      bash "$DISPATCH" "$@" 2>&1)"
  RC=$?
  set -e
}

ledger_start_model() {
  node -e '
const rows = require("fs").readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
const start = rows.filter(row => row.ev === "start" && row.flow === "codex-exec").pop();
process.stdout.write(String(start && start.model));
' "$LEDGER" 2>/dev/null
}

TRUST_PASS_STUB="$TMP/trust-pass.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TRUST_PASS_STUB"
chmod +x "$TRUST_PASS_STUB"
export CODEX_HOOK_TRUST_CHECK="$TRUST_PASS_STUB"

run_dispatch
assert_rc 2 "missing --worktree exits 2" "no-worktree rc=$RC out=$OUT"

run_dispatch --worktree "$TMP/does-not-exist"
assert_rc 2 "nonexistent worktree exits 2" "bad-worktree rc=$RC out=$OUT"

OUTSIDE="$TMP/not-a-worktree"
mkdir -p "$OUTSIDE"
run_dispatch --worktree "$OUTSIDE" do-it
assert_rc 2 "non-worktree directory refused" "outside rc=$RC out=$OUT"
case "$OUT" in *"outside .claude/worktrees"*) pass "outside refusal names the containment rule";; *) fail "outside out: $OUT";; esac

for subargs in "resume --all" "review x" "--json resume --all" "--sandbox workspace-write review"; do
  : > "$LOG"
  # shellcheck disable=SC2086  # word-splitting the fixture is the point
  run_dispatch --worktree "$WT" $subargs
  assert_rc 2 "subcommand refused: $subargs" "sub [$subargs] rc=$RC out=$OUT"
  if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite: $subargs"; else pass "codex not invoked on: $subargs"; fi
done

: > "$LOG"
run_dispatch --worktree "$WT" --json do-it
assert_rc 0 "--json allowed through the allow-list" "json rc=$RC out=$OUT"
LINKED="$TMP/.claude/worktrees/linked-wt"
if ln -s "$TMP/not-a-worktree" "$LINKED" 2>/dev/null && [ -L "$LINKED" ]; then
  run_dispatch --worktree "$LINKED" do-it
  assert_rc 2 "symlinked worktree (physical target outside) refused" "symlink rc=$RC out=$OUT"
  rm -f "$LINKED"
else
  rm -rf "$LINKED"
  pass "symlink escape case skipped (no real symlinks on this platform)"
fi

: > "$LOG"
run_dispatch --worktree "$WT" some-prompt --background
assert_rc 2 "--background refused with exit 2" "background rc=$RC out=$OUT"
case "$OUT" in *"--background refused"*) pass "--background refusal names the rule";; *) fail "background out: $OUT";; esac
if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite --background"; else pass "codex not invoked on --background"; fi

: > "$LOG"; : > "$LEDGER"
run_dispatch --worktree "$WT" do-the-task
assert_rc 0 "default dispatch exits 0" "default rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  "exec --model $CRITIC_MODEL --sandbox workspace-write -c model_reasoning_effort=\"$CRITIC_EFFORT\" do-the-task") pass "$CRITIC_MODEL pin + row effort $CRITIC_EFFORT + sandbox pin injected" ;;
  *) fail "codex args: $(cat "$TMP/codex.args")" ;;
esac
case "$(ledger_start_model)" in
  "$CRITIC_MODEL") pass "run record holds the default model $CRITIC_MODEL" ;;
  *) fail "default run record model: $(ledger_start_model)" ;;
esac

case "$(basename "$(cat "$TMP/codex.cwd")")" in
  "$(basename "$WT")") pass "codex cwd is the worktree" ;;
  *) fail "codex cwd: $(cat "$TMP/codex.cwd")" ;;
esac

: > "$LOG"; : > "$LEDGER"
run_dispatch --worktree "$WT" --model qwen-plus do-it
assert_rc 0 "caller model dispatch exits 0" "caller-model rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  "exec --sandbox workspace-write --model qwen-plus do-it") pass "caller model preserved, sandbox still pinned" ;;
  *) fail "caller-model codex args: $(cat "$TMP/codex.args")" ;;
esac
case "$OUT" in *WARN*) fail "plain caller model unexpectedly warns: $OUT";; *) pass "plain caller model does not warn";; esac
case "$(ledger_start_model)" in
  qwen-plus) pass "run record holds the caller-named model qwen-plus" ;;
  *) fail "caller-model run record model: $(ledger_start_model)" ;;
esac

for model_args in '--model fixture-codex' '--model=fixture-codex' '-m fixture-codex' '-mfixture-codex'; do
  : > "$LEDGER"
  # shellcheck disable=SC2086 # deliberately exercise both one- and two-token forms
  run_dispatch --worktree "$WT" $model_args do-it
  assert_rc 0 "variant override accepted: $model_args" "variant rc=$RC out=$OUT"
  case "$OUT" in *"WARN"*"codex-variant"*) pass "variant warning: $model_args";; *) fail "missing variant warning: $OUT";; esac
  case "$(ledger_start_model)" in
    fixture-codex) pass "run record holds the model named by: $model_args" ;;
    *) fail "run record model for $model_args: $(ledger_start_model)" ;;
  esac
done
for model in gpt-6.2-astra gpt-6.1-sol gpt-6-astra; do
  run_dispatch --worktree "$WT" --model "$model" do-it
  assert_rc 0 "explicit $model accepted" "explicit $model rc=$RC out=$OUT"
  case "$(cat "$TMP/codex.args")" in
    *" --model $model do-it") pass "explicit $model reaches Codex" ;;
    *) fail "explicit $model argv: $(cat "$TMP/codex.args")" ;;
  esac
  case "$OUT" in *WARN*) fail "explicit $model warned: $OUT";; esac
done

printf '%s\n' '{"panel":[{"slug":"codex","model":"fixture-next","effort":"low","provider":"openai-codex","route_provider":"openai-codex","tier":"paid"}]}' > "$TMP/critics.json"
export CODEX_CRITICS_FILE="$TMP/critics.json"
run_dispatch --worktree "$WT" do-it
assert_rc 0 "alternate critic registry accepted" "critic drift rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  'exec --model fixture-next --sandbox workspace-write -c model_reasoning_effort="low" do-it') pass "dispatch default follows changed critic model and effort" ;;
  *) fail "critic drift argv: $(cat "$TMP/codex.args")" ;;
esac
run_dispatch --worktree "$WT" --model explicit-model do-it
case "$(cat "$TMP/codex.args")" in
  'exec --sandbox workspace-write --model explicit-model do-it') pass "explicit model wins over critic registry" ;;
  *) fail "override argv: $(cat "$TMP/codex.args")" ;;
esac
for invalid_registry in 'not json' '{"panel":[]}' '{"panel":[{"slug":"codex","model":"","effort":"high"}]}' \
    '{"panel":[{"slug":"codex","model":"fixture --sandbox danger-full-access","effort":"high"}]}' \
    '{"panel":[{"slug":"codex","model":"*","effort":"high"}]}' \
    '{"panel":[{"slug":"codex","model":"fixture-next"}]}' \
    '{"panel":[{"slug":"codex","model":"fixture-next","effort":""}]}' \
    '{"panel":[{"slug":"codex","model":"fixture-next","effort":"bogus"}]}' \
    '{"panel":[{"slug":"codex","model":"fixture-next","effort":"high --sandbox danger-full-access"}]}'; do
  printf '%s\n' "$invalid_registry" > "$TMP/critics.json"
  : > "$LOG"
  run_dispatch --worktree "$WT" do-it
  assert_rc 2 "invalid registry refuses rather than silently drifting" "invalid registry=$invalid_registry rc=$RC out=$OUT"
  if grep -q codex "$LOG"; then fail "codex invoked despite invalid model registry"; else pass "invalid registry never reaches codex"; fi
done
run_dispatch --worktree "$WT" --model explicit-model do-it
assert_rc 0 "explicit override does not depend on registry parsing" "override with malformed registry rc=$RC out=$OUT"
printf '%s\n' '{"panel":[{"slug":"codex","model":"fixture-next"}]}' > "$TMP/critics.json"
: > "$LOG"
run_dispatch --worktree "$WT" do-it
case "$OUT" in *"codex row has no usable effort"*) pass "row without effort refusal names the cause";; *) fail "no-effort refusal out: $OUT";; esac
run_dispatch --worktree "$WT" --reasoning-effort medium do-it
assert_rc 0 "caller effort does not need the row's effort" "caller effort, effortless row rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  'exec --model fixture-next --sandbox workspace-write -c model_reasoning_effort="medium" do-it') pass "caller effort pinned beside the row model" ;;
  *) fail "caller effort, effortless row argv: $(cat "$TMP/codex.args")" ;;
esac
printf '%s\n' '{"panel":[{"slug":"codex","model":"fixture-next","effort":"xhigh"}]}' > "$TMP/critics.json"
run_dispatch --worktree "$WT" --reasoning-effort low do-it
assert_rc 0 "caller effort over a row effort exits 0" "caller effort over row rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  'exec --model fixture-next --sandbox workspace-write -c model_reasoning_effort="low" do-it') pass "caller effort wins over the row effort" ;;
  *) fail "caller effort over row argv: $(cat "$TMP/codex.args")" ;;
esac
run_dispatch --worktree "$WT" --model explicit-model do-it
assert_rc 0 "caller model with a row effort exits 0" "caller model, row effort rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  'exec --sandbox workspace-write --model explicit-model do-it') pass "caller model gets no row effort" ;;
  *) fail "caller model, row effort argv: $(cat "$TMP/codex.args")" ;;
esac
export CODEX_CRITICS_FILE="$TMP/missing-critics.json"
run_dispatch --worktree "$WT" do-it
assert_rc 0 "unreadable registry uses fallback" "missing registry rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  'exec --model gpt-6.2-sol --sandbox workspace-write do-it') pass "unreadable registry uses named fallback model" ;;
  *) fail "fallback argv: $(cat "$TMP/codex.args")" ;;
esac
unset CODEX_CRITICS_FILE

for bad in "-C" "--cd" "--cd=/tmp/elsewhere" "--add-dir" "--add-dir=/tmp/x" \
           "--dangerously-bypass-approvals-and-sandbox" "--yolo" \
           "--sandbox=danger-full-access" "-s=danger-full-access" \
           "-c" "--config" "-c=sandbox_permissions=full" "--config=x=y" \
           "-p" "--profile" "--profile=wide" "-o" "--output-last-message" "--output-last-message=/tmp/x" \
           "--dangerously-bypass-hook-trust" "--ignore-rules" \
           "-C/tmp/outside" "-csandbox_permissions=x" "-pwide" "-o/tmp/out" "-sdanger-full-access" \
           "--disable" "--disable=hooks" "--enable" "--enable=x" "--full-auto" "--no-such-flag"; do
  : > "$LOG"
  run_dispatch --worktree "$WT" "$bad" /tmp/elsewhere do-it
  assert_rc 2 "refused: $bad" "flag $bad rc=$RC out=$OUT"
  if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite $bad"; else pass "codex not invoked on $bad"; fi
done
for sflag in "--sandbox" "-s"; do
  : > "$LOG"
  run_dispatch --worktree "$WT" "$sflag" danger-full-access do-it
  assert_rc 2 "refused: $sflag danger-full-access (two-arg)" "sandbox-pair $sflag rc=$RC out=$OUT"
  if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite $sflag pair"; else pass "codex not invoked on $sflag pair"; fi
done
: > "$LOG"
run_dispatch --worktree "$WT" --sandbox workspace-write do-it
assert_rc 0 "--sandbox workspace-write allowed" "sandbox-ok rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  "exec --model $CRITIC_MODEL -c model_reasoning_effort=\"$CRITIC_EFFORT\" --sandbox workspace-write do-it") pass "workspace-write passed through with pin" ;;
  *) fail "sandbox-ok codex args: $(cat "$TMP/codex.args")" ;;
esac
: > "$LOG"
run_dispatch --worktree "$WT" -sworkspace-write do-it
assert_rc 0 "-sworkspace-write (attached) allowed" "s-attach rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  "exec --model $CRITIC_MODEL -c model_reasoning_effort=\"$CRITIC_EFFORT\" -sworkspace-write do-it") pass "-s attached registers have_sandbox (no injected --sandbox)" ;;
  *) fail "s-attach codex args: $(cat "$TMP/codex.args")" ;;
esac
: > "$LOG"
run_dispatch --worktree "$WT" -mqwen-plus do-it
assert_rc 0 "-mqwen-plus (attached) allowed" "m-attach rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  "exec --sandbox workspace-write -mqwen-plus do-it") pass "-m attached registers have_model (no injected pin)" ;;
  *) fail "m-attach codex args: $(cat "$TMP/codex.args")" ;;
esac

: > "$LOG"
run_dispatch --worktree "$WT" --model=qwen-plus do-it
assert_rc 0 "--model= equals form exits 0" "model-eq rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  "exec --sandbox workspace-write --model=qwen-plus do-it") pass "--model= form preserved, sandbox still pinned" ;;
  *) fail "model-eq codex args: $(cat "$TMP/codex.args")" ;;
esac
: > "$LOG"
run_dispatch --worktree "$WT" -m qwen-plus do-it
assert_rc 0 "-m short form exits 0" "m-short rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  "exec --sandbox workspace-write -m qwen-plus do-it") pass "-m form preserved, sandbox still pinned" ;;
  *) fail "m-short codex args: $(cat "$TMP/codex.args")" ;;
esac

: > "$LOG"
run_dispatch --worktree "$WT" --background=true do-it
assert_rc 2 "--background= equals form refused" "background-eq rc=$RC out=$OUT"

run_dispatch do-the-task --worktree "$WT"
assert_rc 2 "--worktree not-first exits 2 (positional contract)" "positional rc=$RC out=$OUT"

cat > "$CODEX_STUB" <<EOF
#!/usr/bin/env bash
echo "codex" >> "$LOG"
exit 3
EOF
run_dispatch --worktree "$WT" do-it
assert_rc 3 "codex nonzero exit propagates (rc=3)" "propagate rc=$RC out=$OUT"
cat > "$CODEX_STUB" <<EOF
#!/usr/bin/env bash
echo "codex" >> "$LOG"
printf '%s\n' "\$*" > "$TMP/codex.args"
pwd > "$TMP/codex.cwd"
exit 0
EOF

set +e
OUT="$(CODEX_BIN="$TMP/definitely-not-a-binary" \
    bash "$DISPATCH" --worktree "$WT" do-it 2>&1)"
RC=$?
set -e
assert_rc 127 "missing codex CLI exits 127" "no-codex rc=$RC out=$OUT"
case "$OUT" in *"set CODEX_BIN"*) pass "missing-codex message names CODEX_BIN";; *) fail "no-codex out: $OUT";; esac

SB_REPO="$TMP/sb-repo"
mkdir -p "$SB_REPO"
git -C "$SB_REPO" init -q
git -C "$SB_REPO" config user.email "test@example.com"
git -C "$SB_REPO" config user.name "Test User"
: > "$SB_REPO/README.md"
git -C "$SB_REPO" add README.md
git -C "$SB_REPO" commit -q -m init
SB_WT="$TMP/.claude/worktrees/sb-wt"
git -C "$SB_REPO" worktree add -q "$SB_WT" -b "feat/shared" >/dev/null 2>&1

: > "$LOG"
run_dispatch --worktree "$SB_WT" --shared-branch "feat/shared" do-it
assert_rc 0 "shared-branch happy path exits 0" "sb-happy rc=$RC out=$OUT"
if grep -q codex "$LOG" 2>/dev/null; then pass "codex invoked in shared-branch happy path"; else fail "codex not invoked in shared-branch happy path: $OUT"; fi
sb_status="$(bash "$LOCK_LIB" status "$SB_WT" "feat/shared" 2>&1)" || true
case "$sb_status" in
  free) pass "shared-branch lock released after happy path" ;;
  *) fail "shared-branch lock not released after happy path: $sb_status" ;;
esac

: > "$LOG"
run_dispatch --worktree "$SB_WT" --shared-branch "feat/other" do-it
assert_rc 2 "shared-branch mismatch refused" "sb-mismatch rc=$RC out=$OUT"
case "$OUT" in *"does not match"*) pass "mismatch refusal names both branches";; *) fail "sb-mismatch out: $OUT";; esac
if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite branch mismatch"; else pass "codex not invoked on branch mismatch"; fi

: > "$LOG"
run_dispatch --worktree "$SB_WT" --shared-branch main do-it
assert_rc 2 "shared-branch main refused" "sb-main rc=$RC out=$OUT"
case "$OUT" in *"refuses trunk branch"*) pass "main refusal names the trunk rule";; *) fail "sb-main out: $OUT";; esac
if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite main refusal"; else pass "codex not invoked on main refusal"; fi

: > "$LOG"
echo "dirty" > "$SB_WT/dirty-file.txt"
run_dispatch --worktree "$SB_WT" --shared-branch "feat/shared" do-it
assert_rc 2 "shared-branch dirty tree refused" "sb-dirty rc=$RC out=$OUT"
case "$OUT" in *"uncommitted changes"*) pass "dirty-tree refusal names the rule";; *) fail "sb-dirty out: $OUT";; esac
if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite dirty tree"; else pass "codex not invoked on dirty tree"; fi
rm -f "$SB_WT/dirty-file.txt"

: > "$LOG"
bash "$LOCK_LIB" acquire "$SB_WT" "feat/shared" "external-holder" >/dev/null 2>&1
run_dispatch --worktree "$SB_WT" --shared-branch "feat/shared" do-it
assert_rc 4 "shared-branch lock-held refused with exit 4" "sb-lock-held rc=$RC out=$OUT"
if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite lock held"; else pass "codex not invoked when lock held"; fi
sb_status="$(bash "$LOCK_LIB" status "$SB_WT" "feat/shared" 2>&1)" || true
case "$sb_status" in
  *"external-holder"*) pass "pre-existing lock not clobbered by dispatch's own trap" ;;
  *) fail "pre-existing lock was clobbered: $sb_status" ;;
esac
bash "$LOCK_LIB" release "$SB_WT" "feat/shared" >/dev/null 2>&1

: > "$LOG"
cat > "$CODEX_STUB" <<EOF
#!/usr/bin/env bash
echo "codex" >> "$LOG"
exit 7
EOF
run_dispatch --worktree "$SB_WT" --shared-branch "feat/shared" do-it
assert_rc 7 "shared-branch codex nonzero exit propagates" "sb-codex-rc7 rc=$RC out=$OUT"
sb_status="$(bash "$LOCK_LIB" status "$SB_WT" "feat/shared" 2>&1)" || true
case "$sb_status" in
  free) pass "shared-branch lock released after codex nonzero exit" ;;
  *) fail "shared-branch lock not released after nonzero exit: $sb_status" ;;
esac
cat > "$CODEX_STUB" <<EOF
#!/usr/bin/env bash
echo "codex" >> "$LOG"
printf '%s\n' "\$*" > "$TMP/codex.args"
pwd > "$TMP/codex.cwd"
printf '%s\n' "\${HIMMEL_CODEX_DISPATCH-unset}" > "$TMP/codex.marker"
exit 0
EOF

: > "$LOG"
rm -f "$TMP/jobs-during.txt" "$TMP/codex.pid" "$TMP/reap.args"
SLOW_CODEX_STUB="$TMP/codex-slow-stub"
cat > "$SLOW_CODEX_STUB" <<EOF
#!/usr/bin/env bash
echo "codex" >> "$LOG"
echo \$\$ > "$TMP/codex.pid"
sleep 0.3
ls "\$CODEX_JOBS_DIR" 2>/dev/null > "$TMP/jobs-during.txt"
exit 0
EOF
chmod +x "$SLOW_CODEX_STUB"
set +e
OUT="$(CODEX_BIN="$SLOW_CODEX_STUB" SBL_HELPER="$LOCK_LIB" \
    CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
    HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" \
    bash "$DISPATCH" --worktree "$WT" do-it 2>&1)"
RC=$?
set -e
assert_rc 0 "registry-test dispatch exits 0" "registry rc=$RC out=$OUT"
if grep -q '\.json$' "$TMP/jobs-during.txt" 2>/dev/null; then
  pass "job registry file present during the run"
else
  fail "job registry file missing during run: $(cat "$TMP/jobs-during.txt" 2>/dev/null)"
fi
if [ -z "$(ls "$JOBS_DIR"/*.json 2>/dev/null)" ]; then
  pass "job registry file removed after the run (EXIT trap cleanup)"
else
  fail "job registry file(s) left behind: $(ls "$JOBS_DIR")"
fi
CODEX_CHILD_PID_SEEN="$(cat "$TMP/codex.pid" 2>/dev/null)"
case "$(cat "$TMP/reap.args" 2>/dev/null)" in
  "--root-pid $CODEX_CHILD_PID_SEEN --started-at "*" --kill")
    pass "reap primitive invoked with the codex child's own pid" ;;
  *)
    fail "reap.args: $(cat "$TMP/reap.args" 2>/dev/null) (expected root-pid=$CODEX_CHILD_PID_SEEN)" ;;
esac

: > "$LOG"
run_dispatch --worktree "$WT" --reasoning-effort high do-it
assert_rc 0 "--reasoning-effort two-word form exits 0" "reff-two rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  "exec --model $CRITIC_MODEL --sandbox workspace-write -c model_reasoning_effort=\"high\" do-it") pass "--reasoning-effort translated to -c override, stripped from passthrough" ;;
  *) fail "reff-two codex args: $(cat "$TMP/codex.args")" ;;
esac

: > "$LOG"
run_dispatch --worktree "$WT" --reasoning-effort=xhigh do-it
assert_rc 0 "--reasoning-effort= equals form exits 0" "reff-eq rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  "exec --model $CRITIC_MODEL --sandbox workspace-write -c model_reasoning_effort=\"xhigh\" do-it") pass "--reasoning-effort= translated to -c override" ;;
  *) fail "reff-eq codex args: $(cat "$TMP/codex.args")" ;;
esac

for v in none low medium high xhigh max; do
  : > "$LOG"
  run_dispatch --worktree "$WT" --reasoning-effort "$v" do-it
  assert_rc 0 "--reasoning-effort $v accepted" "reff-enum $v rc=$RC out=$OUT"
done

: > "$LOG"
run_dispatch --worktree "$WT" --reasoning-effort bogus do-it
assert_rc 2 "--reasoning-effort invalid value refused" "reff-bad rc=$RC out=$OUT"
case "$OUT" in *"not in none|low|medium|high|xhigh|max"*) pass "invalid --reasoning-effort names the allowed enum";; *) fail "reff-bad out: $OUT";; esac
if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite invalid --reasoning-effort"; else pass "codex not invoked on invalid --reasoning-effort"; fi

: > "$LOG"
run_dispatch --worktree "$WT" --reasoning-effort=bogus do-it
assert_rc 2 "--reasoning-effort=bogus refused" "reff-eq-bad rc=$RC out=$OUT"
if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite --reasoning-effort=bogus"; else pass "codex not invoked on --reasoning-effort=bogus"; fi

: > "$LOG"
run_dispatch --worktree "$WT" do-it
case "$(cat "$TMP/codex.args")" in
  "exec --model $CRITIC_MODEL --sandbox workspace-write -c model_reasoning_effort=\"$CRITIC_EFFORT\" do-it") pass "no --reasoning-effort -> the row effort is the -c override" ;;
  *) fail "no-reff codex args: $(cat "$TMP/codex.args")" ;;
esac

: > "$LOG"
run_dispatch --worktree "$WT" --reasoning-effort high -c foo=bar do-it
assert_rc 2 "raw -c still refused even alongside --reasoning-effort" "reff-plus-c rc=$RC out=$OUT"
if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite raw -c alongside --reasoning-effort"; else pass "codex not invoked on raw -c alongside --reasoning-effort"; fi

: > "$LOG"
run_dispatch --worktree "$WT" --reasoning-effort medium
assert_rc 0 "--reasoning-effort as sole arg exits 0 (empty positional rebuild)" "reff-only rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  "exec --model $CRITIC_MODEL --sandbox workspace-write -c model_reasoning_effort=\"medium\"") pass "empty-args rebuild after stripping the only two tokens" ;;
  *) fail "reff-only codex args: $(cat "$TMP/codex.args")" ;;
esac

: > "$LOG"
run_dispatch --worktree "$WT" do-it --reasoning-effort
assert_rc 2 "trailing --reasoning-effort with no value refused" "trailing-reff rc=$RC out=$OUT"
if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite trailing bare --reasoning-effort"; else pass "codex not invoked on trailing bare --reasoning-effort"; fi

: > "$LOG"
run_dispatch --worktree "$WT" do-it
assert_rc 0 "plain run exits 0" "ctx-plain rc=$RC out=$OUT"
case "$(cat "$TMP/codex.args")" in
  "exec --model $CRITIC_MODEL --sandbox workspace-write -c model_reasoning_effort=\"$CRITIC_EFFORT\" do-it") pass "a dispatch sets no context window" ;;
  *) fail "ctx-plain codex args: $(cat "$TMP/codex.args")" ;;
esac
if [ "$(cat "$TMP/codex.marker")" = "1" ]; then pass "the dispatcher sets its marker for the codex child"; else fail "dispatch marker: $(cat "$TMP/codex.marker")"; fi
: > "$LOG"
run_dispatch --worktree "$WT" --context-tier 353k do-it
assert_rc 2 "--context-tier is refused" "ctx-gone rc=$RC out=$OUT"
if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite --context-tier"; else pass "codex not invoked on --context-tier"; fi

LANE_TIMEOUT="$(node -e '
const l = require(process.argv[1]).lanes.find(x => x.id === "codex-exec");
process.stdout.write(String(l.dispatch.timeoutSeconds));
' "$SCRIPT_DIR/../lanes/lanes.json" 2>/dev/null)"
# shellcheck disable=SC2016 # the sed script is a literal match against the dispatcher's source text, not an expansion
SCRIPT_DEFAULT="$(sed -n 's/^EXEC_TIMEOUT="${CODEX_EXEC_TIMEOUT:-\([0-9]*\)}"$/\1/p' "$DISPATCH")"
if [ -n "$LANE_TIMEOUT" ] && [ "$LANE_TIMEOUT" = "$SCRIPT_DEFAULT" ]; then
  pass "default watchdog budget matches the codex-exec lane timeoutSeconds ($LANE_TIMEOUT)"
else
  fail "watchdog budget drift: lanes.json=$LANE_TIMEOUT dispatcher=$SCRIPT_DEFAULT"
fi

: > "$LOG"
set +e
OUT="$(CODEX_BIN="$CODEX_STUB" SBL_HELPER="$LOCK_LIB" \
    CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
    HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" CODEX_EXEC_TIMEOUT=nope \
    bash "$DISPATCH" --worktree "$WT" do-it 2>&1)"
RC=$?
set -e
assert_rc 2 "non-numeric CODEX_EXEC_TIMEOUT refused" "bad-timeout rc=$RC out=$OUT"
if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite a malformed budget"; else pass "codex not invoked on a malformed budget"; fi

for bad_to in 86401 99999999999999999999; do
  : > "$LOG"
  set +e
  OUT="$(CODEX_BIN="$CODEX_STUB" SBL_HELPER="$LOCK_LIB" \
      CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
      HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" CODEX_EXEC_TIMEOUT="$bad_to" \
      bash "$DISPATCH" --worktree "$WT" do-it 2>&1)"
  RC=$?
  set -e
  assert_rc 2 "over-ceiling CODEX_EXEC_TIMEOUT=$bad_to refused" "big-timeout $bad_to rc=$RC out=$OUT"
  if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite CODEX_EXEC_TIMEOUT=$bad_to"; else pass "codex not invoked on CODEX_EXEC_TIMEOUT=$bad_to"; fi
done
: > "$LOG"
run_dispatch_to() {
  set +e
  OUT="$(CODEX_BIN="$CODEX_STUB" SBL_HELPER="$LOCK_LIB" \
      CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
      HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" CODEX_EXEC_TIMEOUT="$1" \
      bash "$DISPATCH" --worktree "$WT" do-it 2>&1)"
  RC=$?
  set -e
}
run_dispatch_to 86400
assert_rc 0 "CODEX_EXEC_TIMEOUT at the 86400 ceiling accepted" "ceiling rc=$RC out=$OUT"

: > "$LOG"
printf 'not-a-dir\n' > "$TMP/notdir"
set +e
OUT="$(CODEX_BIN="$CODEX_STUB" SBL_HELPER="$LOCK_LIB" \
    CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
    HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" TMPDIR="$TMP/notdir" \
    bash "$DISPATCH" --worktree "$WT" do-it 2>&1)"
RC=$?
set -e
assert_rc 2 "unusable watchdog flag file refuses the dispatch" "no-flagfile rc=$RC out=$OUT"
case "$OUT" in
  *"refusing to run codex with an unreadable watchdog verdict"*) pass "watchdog-flag refusal names the cause" ;;
  *) fail "no-flagfile message missing: $OUT" ;;
esac
if grep -q codex "$LOG" 2>/dev/null; then fail "codex invoked despite an unusable watchdog flag file"; else pass "codex not invoked when the watchdog cannot report"; fi

: > "$LOG"; : > "$LEDGER"; rm -f "$TMP/grandchild.pid"
HANG_STUB="$TMP/codex-hang-stub"
cat > "$HANG_STUB" <<EOF
#!/usr/bin/env bash
echo "codex" >> "$LOG"
sleep 120 &
echo \$! > "$TMP/grandchild.pid"
sleep 120
EOF
chmod +x "$HANG_STUB"
set +e
OUT="$(CODEX_BIN="$HANG_STUB" SBL_HELPER="$LOCK_LIB" \
    CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
    HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" CODEX_EXEC_TIMEOUT=2 \
    bash "$DISPATCH" --worktree "$WT" do-it 2>&1)"
RC=$?
set -e
assert_rc 124 "watchdog timeout exits 124" "timeout rc=$RC out=$OUT"
case "$OUT" in
  *"codex-exec: TIMEOUT after 2s - killed tree"*) pass "timeout is reported LOUDLY on stderr" ;;
  *) fail "timeout message missing: $OUT" ;;
esac
GCHILD="$(cat "$TMP/grandchild.pid" 2>/dev/null)"
if [ -z "$GCHILD" ]; then
  fail "hang stub never recorded a grandchild pid"
elif kill -0 "$GCHILD" 2>/dev/null; then
  fail "grandchild $GCHILD survived the timeout kill (tree not killed)"
  kill -9 "$GCHILD" 2>/dev/null
else
  pass "grandchild reaped by the timeout tree kill"
fi
if grep -q '"ev":"start".*"flow":"codex-exec"' "$LEDGER" 2>/dev/null \
   || grep -q '"flow":"codex-exec".*"ev":"start"' "$LEDGER" 2>/dev/null; then
  pass "flow-run-ledger carries a codex-exec start row"
else
  fail "no codex-exec start row in the ledger: $(cat "$LEDGER" 2>/dev/null)"
fi
if grep -q '"outcome":"timeout"' "$LEDGER" 2>/dev/null; then
  pass "flow-run-ledger end row carries outcome=timeout"
else
  fail "no outcome=timeout end row: $(cat "$LEDGER" 2>/dev/null)"
fi
if [ -n "$(ls "$JOBS_DIR"/failed/*.json 2>/dev/null)" ]; then
  pass "job registry entry preserved under failed/ on timeout"
else
  fail "timeout deleted the job registry evidence: $(ls -R "$JOBS_DIR" 2>/dev/null)"
fi

rm -rf "$JOBS_DIR"; mkdir -p "$JOBS_DIR"; : > "$LEDGER"
run_dispatch --worktree "$WT" do-it
assert_rc 0 "clean run after the timeout case exits 0" "post-timeout rc=$RC out=$OUT"
if grep -q '"outcome":"complete"' "$LEDGER" 2>/dev/null; then
  pass "flow-run-ledger end row carries outcome=complete on success"
else
  fail "no outcome=complete end row: $(cat "$LEDGER" 2>/dev/null)"
fi
if [ -z "$(ls -A "$JOBS_DIR" 2>/dev/null)" ]; then
  pass "clean run leaves no registry evidence behind"
else
  fail "clean run left registry entries: $(ls -R "$JOBS_DIR")"
fi

: > "$LEDGER"
cat > "$TMP/codex-fail-stub" <<EOF
#!/usr/bin/env bash
echo "codex" >> "$LOG"
exit 9
EOF
chmod +x "$TMP/codex-fail-stub"
set +e
OUT="$(CODEX_BIN="$TMP/codex-fail-stub" SBL_HELPER="$LOCK_LIB" \
    CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
    HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" \
    bash "$DISPATCH" --worktree "$WT" do-it 2>&1)"
RC=$?
set -e
assert_rc 9 "codex nonzero exit still propagates verbatim" "fail-stub rc=$RC out=$OUT"
if grep -q '"outcome":"error"' "$LEDGER" 2>/dev/null; then
  pass "flow-run-ledger end row carries outcome=error"
else
  fail "no outcome=error end row: $(cat "$LEDGER" 2>/dev/null)"
fi
if [ -n "$(ls "$JOBS_DIR"/failed/*.json 2>/dev/null)" ]; then
  pass "job registry entry preserved under failed/ on a nonzero exit"
else
  fail "nonzero exit deleted the job registry evidence"
fi

rm -rf "$JOBS_DIR"; mkdir -p "$JOBS_DIR"
STDIN_STUB="$TMP/codex-stdin-stub"
cat > "$STDIN_STUB" <<EOF
#!/usr/bin/env bash
echo "codex" >> "$LOG"
printf '%s\n' "\$*" > "$TMP/codex.args"
cat > "$TMP/codex.stdin"
exit 0
EOF
chmod +x "$STDIN_STUB"
run_stdin_dispatch() {
  local source="$1"
  shift
  set +e
  OUT="$(CODEX_BIN="$STDIN_STUB" SBL_HELPER="$LOCK_LIB" \
      CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
      HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" CODEX_EXEC_TIMEOUT=2 \
      bash "$DISPATCH" --worktree "$WT" "$@" do-it < "$source" 2>&1)"
  RC=$?
  set -e
}
assert_timeout_reason() {
  if node - "$JOBS_DIR/failed" "$1" <<'NODE'
const fs = require('fs');
const [dir, reason] = process.argv.slice(2);
if (!fs.existsSync(dir)) process.exit(1);
const files = fs.readdirSync(dir).filter(f => f.endsWith('.json'));
if (files.length !== 1) process.exit(1);
const job = JSON.parse(fs.readFileSync(`${dir}/${files[0]}`, 'utf8'));
if (job.reason !== reason || !job.codex_pid || !job.dispatch_pid ||
    !job.worktree || !job.started_at) process.exit(1);
NODE
  then pass "timeout evidence: $1"; else fail "missing/incorrect timeout reason: $1"; fi
}
mkfifo "$TMP/empty-pipe"
exec 9<> "$TMP/empty-pipe"
run_stdin_dispatch "$TMP/empty-pipe"
assert_rc 0 "non-tty empty pipe defaults to EOF without timing out" "stdin-open-pipe rc=$RC out=$OUT"
exec 9>&-

printf 'the brief\nsecond line\n' > "$TMP/brief.txt"
: > "$TMP/codex.stdin"; : > "$TMP/codex.args"
run_stdin_dispatch "$TMP/brief.txt" --stdin-brief
assert_rc 0 "explicit stdin-brief dispatch exits 0" "stdin-brief rc=$RC out=$OUT"
if cmp -s "$TMP/brief.txt" "$TMP/codex.stdin"; then
  pass "--stdin-brief delivers the complete brief"
else
  fail "explicit stdin brief lost or changed"
fi
case "$(cat "$TMP/codex.args")" in
  "exec --model $CRITIC_MODEL --sandbox workspace-write -c model_reasoning_effort=\"$CRITIC_EFFORT\" do-it") pass "wrapper strips --stdin-brief from codex argv" ;;
  *) fail "stdin-brief codex args: $(cat "$TMP/codex.args")" ;;
esac
run_stdin_dispatch "$TMP/brief.txt"
assert_rc 0 "redirected file without opt-in exits 0" "stdin-file-default rc=$RC out=$OUT"
if [ ! -s "$TMP/codex.stdin" ]; then pass "redirected file is ignored without --stdin-brief"; else fail "implicit stdin brief passed through"; fi
run_stdin_dispatch /dev/null
assert_rc 0 "closed-stdin dispatch exits 0 without blocking" "stdin-null rc=$RC out=$OUT"
if [ ! -s "$TMP/codex.stdin" ]; then pass "closed stdin reaches codex as immediate EOF"; else fail "closed stdin delivered content"; fi

cat > "$STDIN_STUB" <<EOF
#!/usr/bin/env bash
printf 'Reading additional input from stdin...\n' >&2
cat > "$TMP/codex.stdin"
EOF
rm -rf "$JOBS_DIR"; mkdir -p "$JOBS_DIR"
exec 9<> "$TMP/empty-pipe"
run_stdin_dispatch "$TMP/empty-pipe" --stdin-brief --json
exec 9>&-
assert_rc 124 "explicit open pipe is still bounded by the watchdog" "stdin-optin-timeout rc=$RC out=$OUT"
assert_timeout_reason 'no events before timeout — stdin pass-through?'

cat > "$STDIN_STUB" <<'EOF'
#!/usr/bin/env bash
printf 'starting up\n' >&2
sleep 120
EOF
rm -rf "$JOBS_DIR"; mkdir -p "$JOBS_DIR"
run_stdin_dispatch /dev/null --json
assert_rc 124 "stderr-only timeout exits 124" "stderr-timeout rc=$RC out=$OUT"
assert_timeout_reason 'no events before timeout — stdin pass-through?'

cat > "$STDIN_STUB" <<'EOF'
#!/usr/bin/env bash
printf '{"type":"thread.started","thread_id":"fixture"}\n'
sleep 120
EOF
rm -rf "$JOBS_DIR"; mkdir -p "$JOBS_DIR"
run_stdin_dispatch /dev/null --json
assert_rc 124 "timeout after events still exits 124" "events-timeout rc=$RC out=$OUT"
assert_timeout_reason 'timeout after 2s'
case "$OUT" in
  *'{"type":"thread.started","thread_id":"fixture"}'*) pass "stdout events still reach the caller" ;;
  *) fail "stdout event was swallowed: $OUT" ;;
esac

REAL_CAT="$(command -v cat)"
mkdir -p "$TMP/slow-relay-bin"
cat > "$TMP/slow-relay-bin/cat" <<EOF
#!/usr/bin/env bash
if [ "\$#" -ne 2 ] || [ "\$2" != - ]; then exec "$REAL_CAT" "\$@"; fi
payload=\$("$REAL_CAT" "\$@")
sleep 1
printf '%s\n' "\$payload"
printf done > "$TMP/relay.done"
EOF
chmod +x "$TMP/slow-relay-bin/cat"
cat > "$STDIN_STUB" <<'EOF'
#!/usr/bin/env bash
printf 'final output\n'
EOF
set +e
PATH="$TMP/slow-relay-bin:$PATH" CODEX_BIN="$STDIN_STUB" \
    CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
    HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" CODEX_EXEC_TIMEOUT=5 \
    bash "$DISPATCH" --worktree "$WT" do-it > "$TMP/relay.stdout" 2> "$TMP/relay.stderr"
RC=$?
set -e
assert_rc 0 "slow stdout relay preserves codex exit status" "relay rc=$RC"
if [ -f "$TMP/relay.done" ] && [ "$(cat "$TMP/relay.stdout")" = 'final output' ]; then
  pass "dispatch waits for stdout forwarding to finish"
else
  fail "dispatch exited before stdout forwarding finished"
fi
sleep 2

cat > "$TMP/slow-relay-bin/cat" <<EOF
#!/usr/bin/env bash
if [ "\$#" -ne 2 ] || [ "\$2" != - ]; then exec "$REAL_CAT" "\$@"; fi
"$REAL_CAT" "\$@" > /dev/null
exit 23
EOF
for child_rc in 0 7; do
  cat > "$STDIN_STUB" <<EOF
#!/usr/bin/env bash
printf 'final output\n'
exit $child_rc
EOF
  set +e
  PATH="$TMP/slow-relay-bin:$PATH" CODEX_BIN="$STDIN_STUB" \
      CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
      HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" CODEX_EXEC_TIMEOUT=5 \
      bash "$DISPATCH" --worktree "$WT" do-it > "$TMP/relay.stdout" 2> "$TMP/relay.stderr"
  RC=$?
  set -e
  if [ "$child_rc" -eq 0 ]; then
    assert_rc 23 "relay failure makes successful codex dispatch fail" "failed relay rc=$RC (expected 23)"
  else
    assert_rc 7 "codex failure takes precedence over relay failure" "failed codex and relay rc=$RC (expected 7)"
  fi
done

cat > "$TMP/slow-relay-bin/cat" <<EOF
#!/usr/bin/env bash
if [ "\$#" -ne 2 ] || [ "\$2" != - ]; then exec "$REAL_CAT" "\$@"; fi
"$REAL_CAT" "\$@" > /dev/null
sleep 120
EOF
cat > "$STDIN_STUB" <<'EOF'
#!/usr/bin/env bash
printf 'final output\n'
exit 0
EOF
rm -rf "$JOBS_DIR"; mkdir -p "$JOBS_DIR"
set +e
PATH="$TMP/slow-relay-bin:$PATH" CODEX_BIN="$STDIN_STUB" \
    CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
    HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" CODEX_EXEC_TIMEOUT=2 \
    bash "$DISPATCH" --worktree "$WT" do-it > "$TMP/relay.stdout" 2> "$TMP/relay.stderr"
RC=$?
set -e
assert_rc 124 "watchdog bounds stalled relay after codex exits" "stalled relay rc=$RC"
assert_timeout_reason 'timeout after 2s'

mkdir -p "$TMP/presence-tmp"
node -e 'const fs = require("fs"); const b = Buffer.alloc(6 * 1024 * 1024); for (let i = 0; i < b.length; i++) b[i] = i % 256; fs.writeFileSync(process.argv[1], b)' "$TMP/payload.bin"
cat > "$STDIN_STUB" <<EOF
#!/usr/bin/env bash
cat "$TMP/payload.bin"
for ((i=0; i<100; i++)); do
  [ "\$(wc -c < "$TMP/large.stdout")" -eq 6291456 ] && break
  sleep 0.05
done
(cd "\$TMPDIR" && wc -c tmp.*) > "$TMP/presence-sizes"
exit \${LARGE_CHILD_RC:-0}
EOF
for child_rc in 0 7; do
  set +e
  TMPDIR="$TMP/presence-tmp" LARGE_CHILD_RC="$child_rc" \
      CODEX_BIN="$STDIN_STUB" \
      CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
      HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" CODEX_EXEC_TIMEOUT=15 \
      bash "$DISPATCH" --worktree "$WT" do-it > "$TMP/large.stdout" 2> "$TMP/large.stderr"
  RC=$?
  set -e
  assert_rc "$child_rc" "large stdout preserves child rc=$child_rc" "large output rc=$RC"
  if node - "$TMP/payload.bin" "$TMP/large.stdout" "$TMP/presence-sizes" <<'NODE'
const fs = require('fs'), crypto = require('crypto');
const [input, output, sizes] = process.argv.slice(2);
const hash = f => crypto.createHash('sha256').update(fs.readFileSync(f)).digest('hex');
if (hash(input) !== hash(output)) { console.error('stdout SHA-256 mismatch'); process.exit(1); }
const rows = fs.readFileSync(sizes, 'utf8').trim().split('\n');
const total = Number(rows[rows.length - 1].trim().split(/\s+/)[0]);
if (total !== 1) { console.error(`presence storage=${total} bytes, expected 1`); process.exit(1); }
NODE
  then pass "6 MiB binary stdout hash matches; presence storage is one byte (rc=$child_rc)"
  else fail "large stdout forwarding or bounded presence tracking (rc=$child_rc)"; fi
done

cat > "$STDIN_STUB" <<'EOF'
#!/usr/bin/env bash
trap 'exit 7' TERM
printf 'event\n'
while :; do sleep 0.1; done
EOF
rm -rf "$JOBS_DIR"; mkdir -p "$JOBS_DIR"
run_stdin_dispatch /dev/null
assert_rc 124 "timeout wins over late child rc=7" "late child rc=$RC out=$OUT"
assert_timeout_reason 'timeout after 2s'

REAL_HOOKS="$SCRIPT_DIR/../../.codex/hooks.json"
REAL_CHAINS="$SCRIPT_DIR/../../.codex/hook-chains.conf"
TRUST_WT="$TMP/.claude/worktrees/trust-wt"
mkdir -p "$TRUST_WT/.codex"
cp "$REAL_HOOKS" "$TRUST_WT/.codex/hooks.json"
git -C "$TRUST_WT" init -q -b main
TRUST_HOME="$TMP/codex-home"
mkdir -p "$TRUST_HOME"

HOOK_HASH_JS="$TMP/hook-hash.js"
cat > "$HOOK_HASH_JS" <<'EOF'
const fs = require("fs");
const crypto = require("crypto");
const label = { PreToolUse: "pre_tool_use", PostToolUse: "post_tool_use", SessionStart: "session_start", SessionEnd: "session_end", UserPromptSubmit: "user_prompt_submit", Stop: "stop" };
const sorted = (v) => Array.isArray(v) ? v.map(sorted)
  : (v && typeof v === "object") ? Object.keys(v).sort().reduce((o, k) => { o[k] = sorted(v[k]); return o; }, {})
  : v;
const version = (v) => "sha256:" + crypto.createHash("sha256").update(JSON.stringify(sorted(v))).digest("hex");
if (process.argv[2] === "--vector") {
  // upstream codex-rs/config/src/fingerprint_tests.rs, the config as TOML parsed to a value
  console.log(version({ rows: [{ z: 2, a: 1 }, { z: 4, a: 3 }], nested: { z: "text", a: true } }));
  process.exit(0);
}
const doc = JSON.parse(fs.readFileSync(process.argv[2], "utf8")).hooks;
for (const [event, groups] of Object.entries(doc)) {
  groups.forEach((g, gi) => g.hooks.forEach((h, hi) => {
    const sessionEnd = event === "SessionEnd";
    const cmd = h.command;
    const handler = { type: "command", command: cmd, async: h.async === true,
      timeout: sessionEnd ? Math.min(Math.max(h.timeout === undefined ? 1 : h.timeout, 1), 3) : Math.max(h.timeout === undefined ? 600 : h.timeout, 1) };
    if (typeof h.statusMessage === "string") handler.statusMessage = h.statusMessage;
    const identity = { event_name: label[event], hooks: [handler] };
    // codex drops the matcher for these events before hashing (matcher_pattern_for_event)
    if (typeof g.matcher === "string" && !["stop", "user_prompt_submit", "interrupt"].includes(label[event])) identity.matcher = g.matcher;
    console.log(label[event] + ":" + gi + ":" + hi + "\t" + version(identity));
  }));
}
EOF

trust_config() {
  node -e '
const fs = require("fs");
const { execFileSync } = require("child_process");
const [helper, hooks, wt, skip, off, skipKey, staleKey, out] = process.argv.slice(1);
let text = "[hooks.state]\n\n", n = 0;
for (const row of execFileSync("node", [helper, hooks], { encoding: "utf8" }).trim().split("\n")) {
  const [key, hash] = row.split("\t");
  const idx = key.startsWith("pre_tool_use:") ? n++ : -1;
  if (String(idx) === skip || key === skipKey) continue;
  text += "[hooks.state.\x27" + wt + "/.codex/hooks.json:" + key + "\x27]\n";
  if (String(idx) === off) text += "enabled = false\n";
  text += "trusted_hash = \"" + (key === staleKey ? "sha256:" + "ab".repeat(32) : hash) + "\"\n\n";
}
fs.writeFileSync(out, text);
' "$HOOK_HASH_JS" "$TRUST_WT/.codex/hooks.json" "$1" "${2:--}" "${3:--}" "${4:--}" "${5:--}" "$TRUST_HOME/config.toml"
}

run_trust() {
  set +e
  OUT="$(env -u CODEX_HOOK_TRUST_CHECK CODEX_HOME="$TRUST_HOME" \
      CODEX_BIN="$CODEX_STUB" SBL_HELPER="$LOCK_LIB" \
      CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
      HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" \
      bash "$DISPATCH" --worktree "$1" do-it 2>&1)"
  RC=$?
  set -e
}

: > "$LOG"; : > "$TRUST_HOME/config.toml"
rm -rf "$JOBS_DIR"; mkdir -p "$JOBS_DIR"
run_trust "$TRUST_WT"
assert_rc 2 "untrusted worktree hooks refused" "16a rc=$RC out=$OUT"
case "$OUT" in *"$TRUST_WT"*"not trusted"*) pass "refusal names the worktree and the trust state";; *) fail "16a out: $OUT";; esac
case "$OUT" in *"trust"*"interactive"*|*"interactive"*"trust"*) pass "refusal names a remedy";; *) fail "16a remedy missing: $OUT";; esac
case "$OUT" in *--dangerously-bypass-hook-trust*) fail "refusal suggests the bypass flag";; *) pass "refusal never suggests the bypass flag";; esac
if grep -q '^codex$' "$LOG" 2>/dev/null; then fail "codex invoked with untrusted hooks"; else pass "codex not invoked with untrusted hooks"; fi
if [ -z "$(ls "$JOBS_DIR" 2>/dev/null)" ]; then pass "refusal leaves no job registry entry"; else fail "16a left registry: $(ls "$JOBS_DIR")"; fi

: > "$LOG"
trust_config "$TRUST_WT"
run_trust "$TRUST_WT"
assert_rc 0 "fully trusted worktree dispatches" "16b rc=$RC out=$OUT"
if grep -q '^codex$' "$LOG" 2>/dev/null; then pass "codex invoked when hooks are trusted"; else fail "16b codex not invoked"; fi

: > "$LOG"
trust_config "$TRUST_WT" - - "pre_tool_use:0:0"
run_trust "$TRUST_WT"
assert_rc 2 "a single untrusted PreToolUse hook refuses" "16c rc=$RC out=$OUT"
case "$OUT" in *"pre_tool_use:0:0"*) pass "refusal names the missing hook key";; *) fail "16c out: $OUT";; esac

: > "$LOG"
trust_config "$TRUST_WT" - 0
run_trust "$TRUST_WT"
assert_rc 2 "a disabled hook refuses" "16d rc=$RC out=$OUT"

: > "$LOG"
trust_config "$TMP/.claude/worktrees/some-other-wt"
run_trust "$TRUST_WT"
assert_rc 2 "trust for another worktree path does not count" "16e rc=$RC out=$OUT"

: > "$LOG"
run_trust "$WT"
assert_rc 2 "worktree with no .codex/hooks.json refused" "16f rc=$RC out=$OUT"

PRIM="$TMP/primary"
mkdir -p "$PRIM"
git -C "$PRIM" init -q -b main
git -C "$PRIM" -c user.name=t -c user.email=t@t.invalid commit -q --allow-empty -m init
PRIM_WT="$PRIM/.claude/worktrees/prim-wt"
git -C "$PRIM" worktree add -q -b prim-wt "$PRIM_WT"
mkdir -p "$PRIM_WT/.codex"
cp "$REAL_HOOKS" "$REAL_CHAINS" "$PRIM_WT/.codex/"
mkdir -p "$PRIM/.codex"
cp "$REAL_HOOKS" "$REAL_CHAINS" "$PRIM/.codex/"
node -e '
const fs = require("fs");
const { execFileSync } = require("child_process");
const [helper, hooks, root, out] = process.argv.slice(1);
let text = "[hooks.state]\n\n";
for (const row of execFileSync("node", [helper, hooks], { encoding: "utf8" }).trim().split("\n")) {
  const [key, hash] = row.split("\t");
  text += "[hooks.state.\"" + root + "/.codex/hooks.json:" + key + "\"]\n";
  text += "trusted_hash = \"" + hash + "\"\n\n";
}
fs.writeFileSync(out, text);
' "$HOOK_HASH_JS" "$PRIM_WT/.codex/hooks.json" "$PRIM" "$TRUST_HOME/config.toml"
: > "$LOG"
run_trust "$PRIM_WT"
assert_rc 0 "trust keyed to the primary checkout counts for its worktree" "16g rc=$RC out=$OUT"

trust_config "$PRIM_WT"
: > "$LOG"
run_trust "$PRIM_WT"
assert_rc 2 "worktree-path trust does not count when codex keys to the primary" "16h rc=$RC out=$OUT"

EMPTY_WT="$TMP/empty-wt"
mkdir -p "$EMPTY_WT/.codex"
git -C "$EMPTY_WT" init -q -b main
printf '%s' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[]}]}}' > "$EMPTY_WT/.codex/hooks.json"
: > "$TRUST_HOME/config.toml"
: > "$LOG"
run_trust "$EMPTY_WT"
assert_rc 2 "PreToolUse with only empty groups refused" "16i rc=$RC out=$OUT"

VEC="$(node "$HOOK_HASH_JS" --vector)"
if [ "$VEC" = "sha256:a5e4c8fbdbc75d185b0f2b5291bfb2de10e8c523d6c89248876fd78a97c83176" ]; then pass "17a hash helper reproduces codex's upstream fingerprint vector"; else fail "17a vector: $VEC"; fi

: > "$LOG"
trust_config "$TRUST_WT" - - - "pre_tool_use:0:0"
run_trust "$TRUST_WT"
assert_rc 2 "a stale trusted_hash refuses" "17b rc=$RC out=$OUT"
case "$OUT" in *"pre_tool_use:0:0"*) pass "17b refusal names the stale hook";; *) fail "17b out: $OUT";; esac
if grep -q '^codex$' "$LOG" 2>/dev/null; then fail "17b codex invoked on a stale hash"; else pass "17b codex not invoked on a stale hash"; fi

: > "$LOG"
trust_config "$TRUST_WT"
cp "$TRUST_WT/.codex/hooks.json" "$TMP/hooks.json.good"
sed 's/chain:before"/chain:before-v2"/' "$TMP/hooks.json.good" > "$TRUST_WT/.codex/hooks.json"
run_trust "$TRUST_WT"
assert_rc 2 "hooks.json edited after trust refuses" "17c rc=$RC out=$OUT"
cp "$TMP/hooks.json.good" "$TRUST_WT/.codex/hooks.json"

: > "$LOG"
trust_config "$TRUST_WT" - - "post_tool_use:0:0"
run_trust "$TRUST_WT"
assert_rc 2 "an untrusted non-PreToolUse hook refuses" "17d rc=$RC out=$OUT"
case "$OUT" in *"post_tool_use:0:0"*) pass "17d refusal names the post_tool_use hook";; *) fail "17d out: $OUT";; esac

NOGIT_WT="$TMP/.claude/worktrees/nogit-wt"
mkdir -p "$NOGIT_WT/.codex"
cp "$REAL_HOOKS" "$NOGIT_WT/.codex/hooks.json"
node -e '
const fs = require("fs");
const { execFileSync } = require("child_process");
const [helper, hooks, root, out] = process.argv.slice(1);
let text = "[hooks.state]\n\n";
for (const row of execFileSync("node", [helper, hooks], { encoding: "utf8" }).trim().split("\n")) {
  const [key, hash] = row.split("\t");
  text += "[hooks.state.\x27" + root + "/.codex/hooks.json:" + key + "\x27]\ntrusted_hash = \"" + hash + "\"\n\n";
}
fs.writeFileSync(out, text);
' "$HOOK_HASH_JS" "$NOGIT_WT/.codex/hooks.json" "$NOGIT_WT" "$TRUST_HOME/config.toml"
: > "$LOG"
run_trust "$NOGIT_WT"
assert_rc 2 "an unresolvable primary checkout refuses (no fallback to the worktree path)" "17e rc=$RC out=$OUT"
case "$OUT" in *"primary"*) pass "17e refusal names the primary checkout";; *) fail "17e out: $OUT";; esac

: > "$LOG"
trust_config "$TRUST_WT"
run_trust "$TRUST_WT"
assert_rc 0 "correct hashes on every event dispatch" "17f rc=$RC out=$OUT"

BYPASS_BIN="$TMP/codex-bypass-wrapper"
cat > "$BYPASS_BIN" <<EOF
#!/usr/bin/env bash
echo "codex" >> "$LOG"
exec "$CODEX_STUB" --dangerously-bypass-hook-trust "\$@"
EOF
chmod +x "$BYPASS_BIN"
: > "$LOG"
set +e
OUT="$(CODEX_BIN="$BYPASS_BIN" SBL_HELPER="$LOCK_LIB" \
    CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" \
    bash "$DISPATCH" --worktree "$WT" do-it 2>&1)"
RC=$?
set -e
assert_rc 2 "a CODEX_BIN wrapper carrying the hook-trust bypass is refused" "17g rc=$RC out=$OUT"
if grep -q '^codex$' "$LOG" 2>/dev/null; then fail "17g wrapper was launched"; else pass "17g wrapper not launched"; fi

mkdir -p "$TMP/shimlink" "$TMP/wrapbin"
ln -sf "$SCRIPT_DIR/codex-exec-shim.sh" "$TMP/shimlink/codex"
cp "$BYPASS_BIN" "$TMP/wrapbin/codex"
: > "$LOG"
set +e
OUT="$(env -u CODEX_BIN "PATH=$TMP/shimlink:$TMP/wrapbin:$PATH" SBL_HELPER="$LOCK_LIB" \
    CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" \
    bash "$DISPATCH" --worktree "$WT" do-it 2>&1)"
RC=$?
set -e
assert_rc 2 "a wrapper named codex behind the shim is refused too" "17g2 rc=$RC out=$OUT"
if grep -q '^codex$' "$LOG" 2>/dev/null; then fail "17g2 wrapper was launched"; else pass "17g2 wrapper not launched"; fi
: > "$LOG"
set +e
OUT="$(env CODEX_BIN="$TMP/shimlink/codex" "PATH=$TMP/shimlink:$TMP/wrapbin:$PATH" SBL_HELPER="$LOCK_LIB" \
    CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" \
    bash "$DISPATCH" --worktree "$WT" do-it 2>&1)"
RC=$?
set -e
assert_rc 2 "17g3 a CODEX_BIN naming the shim exits 2" "17g3 rc=$RC out=$OUT"
case "$OUT" in *"is the shim itself"*) pass "17g3 the shim names the refusal" ;; *) fail "17g3 no shim refusal text: $OUT" ;; esac
GREP_RC=0
grep -qx codex "$LOG" || GREP_RC=$?
if [ "$GREP_RC" -eq 1 ]; then pass "17g3 a CODEX_BIN naming the shim launches nothing"; else fail "17g3 the wrapper behind the shim ran or the log is unreadable (grep rc=$GREP_RC)"; fi
mkdir -p "$TMP/stubbin"
cp "$CODEX_STUB" "$TMP/stubbin/codex"
: > "$LOG"
rm -f "$TMP/codex.marker"
set +e
OUT="$(env -u CODEX_BIN "PATH=$TMP/shimlink:$TMP/stubbin:$PATH" SBL_HELPER="$LOCK_LIB" \
    CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" \
    bash "$DISPATCH" --worktree "$WT" do-it 2>&1)"
RC=$?
set -e
assert_rc 0 "17g4 a normal dispatch through the shim exits 0" "17g4 rc=$RC out=$OUT"
if grep -qx codex "$LOG" && [ "$(cat "$TMP/codex.marker" 2>/dev/null)" = unset ]; then pass "17g4 the shim routes a normal dispatch to the real codex and strips the marker"; else fail "17g4 real codex not reached or marker leaked (marker=$(cat "$TMP/codex.marker" 2>/dev/null))"; fi

if node -e '
const r = require(process.argv[1])["scripts/codex/dispatch-codex-exec.sh"];
const v = (r && r.seam_env_vars) || [];
process.exit(v.includes("CODEX_BIN") && v.includes("CODEX_HOOK_TRUST_CHECK") ? 0 : 1);
' "$SCRIPT_DIR/../chokepoints.json"; then pass "17h CODEX_BIN + CODEX_HOOK_TRUST_CHECK registered as chokepoint seams"; else fail "17h chokepoints.json lacks the codex dispatch seams"; fi

trust_keyed() {
  node -e '
const fs = require("fs");
const { execFileSync } = require("child_process");
const [helper, hooks, root, out] = process.argv.slice(1);
let text = "[hooks.state]\n\n";
for (const row of execFileSync("node", [helper, hooks], { encoding: "utf8" }).trim().split("\n")) {
  const [key, hash] = row.split("\t");
  text += "[hooks.state.\x27" + root + "/.codex/hooks.json:" + key + "\x27]\ntrusted_hash = \"" + hash + "\"\n\n";
}
fs.writeFileSync(out, text);
' "$HOOK_HASH_JS" "$1" "$2" "$3"
}

REAL_WT="$TMP/.claude/worktrees/real-codex-wt"
mkdir -p "$REAL_WT/.codex"
git -C "$REAL_WT" init -q -b main
cat > "$REAL_WT/.codex/hooks.json" <<'EOF'
{"hooks":{
"PreToolUse":[{"matcher":".*","hooks":[{"type":"command","command":".codex/run-hook.sh --sandbox guard-leg-context-handoff.sh","commandWindows":".codex/run-hook.cmd --sandbox guard-leg-context-handoff.sh","timeout":15}]}],
"PostToolUse":[{"matcher":"Bash","hooks":[
{"type":"command","command":".codex/run-hook.sh --sandbox detect-dirty-primary.sh","commandWindows":".codex/run-hook.cmd --sandbox detect-dirty-primary.sh","timeout":15},
{"type":"command","command":".codex/run-hook.sh --sandbox memory-bash-line-check.sh","commandWindows":".codex/run-hook.cmd --sandbox memory-bash-line-check.sh","timeout":15}]}],
"SessionStart":[{"hooks":[{"type":"command","command":".codex/run-hook.sh --sandbox --lifecycle check-update-available.sh+inject-initiative.sh+inject-where-are-we.sh+inject-doc-freshness.sh+record-primary-baseline.sh","commandWindows":".codex/run-hook.cmd --sandbox --lifecycle check-update-available.sh+inject-initiative.sh+inject-where-are-we.sh+inject-doc-freshness.sh+record-primary-baseline.sh","timeout":60}]}],
"Stop":[{"hooks":[
{"type":"command","command":".codex/run-hook.sh --sandbox --lifecycle refresh-where-are-we-on-end.sh","commandWindows":".codex/run-hook.cmd --sandbox --lifecycle refresh-where-are-we-on-end.sh","timeout":15},
{"type":"command","command":".codex/run-hook.sh --sandbox --lifecycle jira-nudge-on-end.sh","commandWindows":".codex/run-hook.cmd --sandbox --lifecycle jira-nudge-on-end.sh","timeout":15},
{"type":"command","command":".codex/run-hook.sh --sandbox --lifecycle end-session-wiki.sh","commandWindows":".codex/run-hook.cmd --sandbox --lifecycle end-session-wiki.sh","timeout":30}]}],
"SessionEnd":[{"hooks":[{"type":"command","command":".codex/run-hook.sh --sandbox --lifecycle telegram-session-end.sh","commandWindows":".codex/run-hook.cmd --sandbox --lifecycle telegram-session-end.sh","timeout":3}]}]}}
EOF
{
  echo "[hooks.state]"; echo
  while IFS=' ' read -r key hash; do
    printf "[hooks.state.'%s/.codex/hooks.json:%s']\ntrusted_hash = \"%s\"\n\n" "$REAL_WT" "$key" "$hash"
  done <<'EOF'
pre_tool_use:0:0 sha256:b2958fcf295ae1c660aacb3a3bc4952c7b6096c464c87bef05f8812586476d7b
post_tool_use:0:0 sha256:74a2f199cd3d1fe8dfc021279c3856b8af90c9a1cbe8e2bd656c287174aac95e
post_tool_use:0:1 sha256:b9ec4431e6733f81b2da62571b683dc6ccd3a533033b6243aae303c7be2a0d93
session_start:0:0 sha256:a967b1e73acf6256090689cb3587f874ea0bc8a7f1d30d387a10cd496c012bdf
session_end:0:0 sha256:24cb0594d1890fa8f5eb120c48d92c8066899c42fcd0d104e3d19b2c7d3f78ac
stop:0:0 sha256:cda00ca3025ef438d2300c961c766219037571325297405e432b002593ba4994
stop:0:1 sha256:0b41497a42af0085dccfd642b5e9b0f33e92cd2301aabbbf187192a38e52cee2
stop:0:2 sha256:8391457cacc37a8e7242b1193c63750e5898cf59adda607950af912f6954b337
EOF
} > "$TRUST_HOME/config.toml"
: > "$LOG"
run_trust "$REAL_WT"
assert_rc 0 "hashes written by real codex 0.161.0 are accepted" "18a rc=$RC out=$OUT"
cp "$REAL_WT/.codex/hooks.json" "$TMP/real-hooks.good"
sed 's/jira-nudge-on-end.sh/jira-nudge-on-end-v2.sh/g' "$TMP/real-hooks.good" > "$REAL_WT/.codex/hooks.json"
: > "$LOG"
run_trust "$REAL_WT"
assert_rc 2 "a real-codex hash goes stale when its hook is edited" "18b rc=$RC out=$OUT"
case "$OUT" in *"stop:0:1"*) pass "18b refusal names stop:0:1";; *) fail "18b out: $OUT";; esac
cp "$TMP/real-hooks.good" "$REAL_WT/.codex/hooks.json"

trust_keyed "$PRIM/.codex/hooks.json" "$PRIM" "$TRUST_HOME/config.toml"
: > "$LOG"
run_trust "$PRIM_WT"
assert_rc 0 "18c linked worktree equal to the trusted primary dispatches" "rc=$RC out=$OUT"
sed 's/chain:before/chain:before-v2/' "$PRIM/.codex/hooks.json" > "$PRIM_WT/.codex/hooks.json"
: > "$LOG"
run_trust "$PRIM_WT"
assert_rc 2 "18d a worktree hooks.json edited away from the primary refuses" "rc=$RC out=$OUT"
case "$OUT" in *"differs"*"primary"*) pass "18d refusal says the primary's hooks are the ones in effect";; *) fail "18d out: $OUT";; esac
cp "$REAL_HOOKS" "$PRIM_WT/.codex/hooks.json"
sed 's/chain:before/chain:before-v2/' "$REAL_HOOKS" > "$PRIM/.codex/hooks.json"
: > "$LOG"
run_trust "$PRIM_WT"
assert_rc 2 "18e a primary edited under a stale worktree copy refuses" "rc=$RC out=$OUT"
cp "$PRIM/.codex/hooks.json" "$PRIM_WT/.codex/hooks.json"
: > "$LOG"
run_trust "$PRIM_WT"
assert_rc 2 "18f an edited primary with a stale trusted_hash refuses" "rc=$RC out=$OUT"
case "$OUT" in *"stale trusted_hash"*) pass "18f refusal names the stale hash";; *) fail "18f out: $OUT";; esac
cp "$REAL_HOOKS" "$PRIM/.codex/hooks.json"
trust_keyed "$PRIM/.codex/hooks.json" "$PRIM" "$TRUST_HOME/config.toml"
mv "$PRIM_WT/.codex/hooks.json" "$TMP/prim-wt-hooks.json.away"
: > "$LOG"
run_trust "$PRIM_WT"
assert_rc 2 "18g a worktree missing hooks.json beside a primary refuses" "rc=$RC out=$OUT"
rm "$TMP/prim-wt-hooks.json.away"
cp "$REAL_HOOKS" "$PRIM_WT/.codex/hooks.json"
sed 's/ block-git-stash\.sh//' "$REAL_CHAINS" > "$PRIM_WT/.codex/hook-chains.conf"
: > "$LOG"
run_trust "$PRIM_WT"
assert_rc 2 "18h a worktree whose chain list differs from the primary refuses" "rc=$RC out=$OUT"
case "$OUT" in *"hook-chains.conf differs"*) pass "18h refusal names the list";; *) fail "18h out: $OUT";; esac
rm "$PRIM_WT/.codex/hook-chains.conf"
cp "$TMP/real-hooks.good" "$PRIM_WT/.codex/hooks.json"
: > "$LOG"
run_trust "$PRIM_WT"
assert_rc 0 "18i a worktree from before the chain list runs the primary's checks and dispatches" "rc=$RC out=$OUT"
mv "$PRIM/.codex/hook-chains.conf" "$TMP/prim-chains.away"
: > "$LOG"
run_trust "$PRIM_WT"
assert_rc 2 "18j the same worktree beside a primary without a list refuses" "rc=$RC out=$OUT"
mv "$TMP/prim-chains.away" "$PRIM/.codex/hook-chains.conf"
cp "$REAL_HOOKS" "$PRIM_WT/.codex/hooks.json"
cp "$REAL_CHAINS" "$PRIM_WT/.codex/"

SHAPE_WT="$TMP/.claude/worktrees/shape-wt"
mkdir -p "$SHAPE_WT/.codex"
git -C "$SHAPE_WT" init -q -b main
trust_keyed "$REAL_HOOKS" "$SHAPE_WT" "$TRUST_HOME/config.toml"
shape_case() {
  node -e '
const fs = require("fs");
const text = fs.readFileSync(process.argv[1], "utf8");
const r = new Function("d", "text", process.argv[2])(JSON.parse(text), text);
fs.writeFileSync(process.argv[3], (typeof r === "string" || Buffer.isBuffer(r)) ? r : JSON.stringify(r, null, 2));
' "$REAL_HOOKS" "$4" "$SHAPE_WT/.codex/hooks.json"
  : > "$LOG"
  run_trust "$SHAPE_WT"
  assert_rc "$2" "$1" "rc=$RC out=$OUT"
  case "$OUT" in *"$3"*) pass "$1 message names its cause";; *) fail "$1 out: $OUT";; esac
}
shape_case "18h unknown top-level field" 2 "unknown top-level field" 'd.extra = 1; return d;'
shape_case "18i wrong type (timeout string)" 2 "timeout is not a non-negative integer" 'd.hooks.PreToolUse[0].hooks[0].timeout = "60"; return d;'
shape_case "18j duplicate key" 2 "duplicate key" 'return text.replace("\"timeout\": 60", "\"timeout\": 60, \"timeout\": 60");'
shape_case "18k hooks.hooks fallback shape (no hooks wrapper)" 2 "codex would load no hooks" 'return d.hooks;'
shape_case "18l group hooks not an array" 2 "is not an array" 'd.hooks.Stop[0].hooks = {}; return d;'
shape_case "18m invalid matcher regex" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "("; return d;'
shape_case "18o u64 overflow (additionalContextLimit 1e20)" 2 "outside the accepted grammar" 'd.hooks.Stop[0].hooks[0].additionalContextLimit = 1e20; return d;'
shape_case "18p matcher with lookahead (JS-only regex syntax)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "Bash(?=x)"; return d;'
shape_case "18q matcher with backreference (JS-only regex syntax)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "(a)\\1"; return d;'
shape_case "18r float-syntax timeout (60.0)" 2 "outside the accepted grammar" 'return text.replace("\"timeout\": 60", "\"timeout\": 60.0");'
shape_case "18t JSON booleans stay booleans (async true parses, only the hash is stale)" 2 "stale trusted_hash" 'd.hooks.PreToolUse[0].hooks[0].async = true; return d;'
shape_case "18u -0 timeout (serde reads F64 -0.0)" 2 "outside the accepted grammar" 'return text.replace("\"timeout\": 60", "\"timeout\": -0");'
shape_case "18v lone surrogate escape in description" 2 "lone surrogate" 'd.description = "PLACE"; return JSON.stringify(d).replace("PLACE", "\\ud800");'
shape_case "18w invalid UTF-8 byte in description" 2 "not valid" 'd.description = "aPLACEb"; const [a, b] = JSON.stringify(d).split("PLACE"); return Buffer.concat([Buffer.from(a), Buffer.from([0xff]), Buffer.from(b)]);'
shape_case "18s matcher with unknown letter escape" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "a\\qb"; return d;'
shape_case "18x matcher with malformed hex escape (\\xZZ)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "a\\xZZ"; return d;'
shape_case "18y matcher with hex escape (\\x41)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "a\\x41"; return d;'
shape_case "18z matcher with start-anchor escape (\\A)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "\\Aa"; return d;'
shape_case "18aa matcher with unicode class (\\p{L})" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "\\p{L}"; return d;'
shape_case "18ab matcher with octal escape (\\0)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "a\\0"; return d;'
shape_case "18af matcher with stray brace (a{)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "a{"; return d;'
shape_case "18ag matcher with lone bracket (a])" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "a]"; return d;'
shape_case "18ac escaped dot refused" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "a\\.b"; return d;'
shape_case "18ad class and boundary escapes refused" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "\\bfoo\\d\\s\\W"; return d;'
shape_case "18ae escaped pipe and paren refused" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "a\\|b\\(c\\)"; return d;'
shape_case "18ah matcher [\\b] (backspace in a class)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "[\\b]"; return d;'
shape_case "18ai matcher [] (empty class)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "[]"; return d;'
shape_case "18aj matcher [^] (negated empty class)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "[^]"; return d;'
shape_case "18ak matcher a{4294967296} (repetition past the Rust limit)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "a{4294967296}"; return d;'
shape_case "18al matcher nested 300 groups" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "(".repeat(300) + "a" + ")".repeat(300); return d;'
shape_case "18am matcher with empty alternative (a||b)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "a||b"; return d;'
shape_case "18an matcher with repeated quantifier (a**)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "a**"; return d;'
shape_case "18ao unknown handler field with 1e400" 2 "outside the accepted grammar" 'return text.replace("\"timeout\": 60", "\"timeout\": 60, \"extra\": 1e400");'
shape_case "18ap unknown handler field with a 400-digit integer" 2 "outside the accepted grammar" 'return text.replace("\"timeout\": 60", "\"timeout\": 60, \"extra\": " + "9".repeat(400));'
shape_case "18aq nesting deeper than serde limit (200)" 2 "nesting deeper than 32" 'd.description = "PLACE"; return JSON.stringify(d).replace("\"PLACE\"", "[".repeat(200) + "]".repeat(200));'
shape_case "18ar nesting deeper than 32 but inside serde limit (50)" 2 "nesting deeper than 32" 'd.description = "PLACE"; return JSON.stringify(d).replace("\"PLACE\"", "[".repeat(50) + "]".repeat(50));'
shape_case "18as unknown handler field (extra:1)" 2 "unknown field" 'd.hooks.PreToolUse[0].hooks[0].extra = 1; return d;'
shape_case "18at unknown group field" 2 "unknown field" 'd.hooks.PreToolUse[0].extra = "x"; return d;'
shape_case "18au unknown event key" 2 "unknown hook event" 'd.hooks.NotAnEvent = []; return d;'
shape_case "18av grammar-conformant matcher allowed" 2 "stale trusted_hash" 'd.hooks.PreToolUse[0].matcher = "Bash|Read.*(a|b)+?$"; return d;'
shape_case "18n matcher on a Stop group is ignored" 0 "" 'd.hooks.Stop[0].matcher = "Bash"; return d;'

shape_case "18aw matcher far past the compile-size limit (100000 dots)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = ".".repeat(100000); return d;'
shape_case "18ax matcher at the length cap (1024) still parses" 2 "stale trusted_hash" 'd.hooks.PreToolUse[0].matcher = "a".repeat(1024); return d;'
shape_case "18ay matcher one past the length cap (1025)" 2 "regular expression" 'd.hooks.PreToolUse[0].matcher = "a".repeat(1025); return d;'
shape_case "18az empty command" 2 "command is empty" 'd.hooks.PreToolUse[0].hooks[0].command = ""; return d;'
shape_case "18ba whitespace-only command" 2 "command is empty" 'd.hooks.PreToolUse[0].hooks[0].command = " \t\n "; return d;'
shape_case "18bb NBSP-only command (Unicode White_Space)" 2 "command is empty" 'd.hooks.PreToolUse[0].hooks[0].command = String.fromCharCode(0xa0); return d;'
shape_case "18bc BOM-only command is not White_Space to Rust" 2 "stale trusted_hash" 'd.hooks.PreToolUse[0].hooks[0].command = String.fromCharCode(0xfeff); return d;'

: > "$LOG"
trust_config "$TRUST_WT"
run_trust "$TRUST_WT"
assert_rc 0 "19a baseline: fully trusted config dispatches" "rc=$RC out=$OUT"
toml_edit() {
  trust_config "$TRUST_WT"
  node -e '
const fs = require("fs");
const { execFileSync } = require("child_process");
const [helper, hooks, wt, cfg, mut] = process.argv.slice(1);
const rows = execFileSync("node", [helper, hooks], { encoding: "utf8" }).trim().split("\n").map((r) => r.split("\t"));
const hash = rows.find((r) => r[0] === "pre_tool_use:0:0")[1];
const header = "[hooks.state.\x27" + wt + "/.codex/hooks.json:pre_tool_use:0:0\x27]";
const r = new Function("text", "header", "hash", mut)(fs.readFileSync(cfg, "utf8"), header, hash);
fs.writeFileSync(cfg, r);
' "$HOOK_HASH_JS" "$TRUST_WT/.codex/hooks.json" "$TRUST_WT" "$TRUST_HOME/config.toml" "$4"
  : > "$LOG"
  run_trust "$TRUST_WT"
  assert_rc "$2" "$1" "rc=$RC out=$OUT"
  if [ -n "$3" ]; then case "$OUT" in *"$3"*) pass "$1 names its cause";; *) fail "$1 out: $OUT";; esac; fi
}
toml_edit "19b enabled = \"yes\" (non-boolean) is a discarded entry" 2 "pre_tool_use:0:0" 'return text.replace(header + "\n", header + "\nenabled = \"yes\"\n");'
toml_edit "19c enabled = true stays trusted" 0 "" 'return text.replace(header + "\n", header + "\nenabled = true\n");'
toml_edit "19d header inside a multi-line basic string is not a table" 2 "pre_tool_use:0:0" 'const at = text.indexOf(header); const end = text.indexOf("\n\n", at) + 2; return "note = \"\"\"\n" + text.slice(at, end) + "\"\"\"\n" + text.slice(0, at) + text.slice(end);'
toml_edit "19e header inside a multi-line literal string is not a table" 2 "pre_tool_use:0:0" 'const at = text.indexOf(header); const end = text.indexOf("\n\n", at) + 2; return "note = \x27\x27\x27\n" + text.slice(at, end) + "\x27\x27\x27\n" + text.slice(0, at) + text.slice(end);'
toml_edit "19f entry after a closed multi-line string still counts" 0 "" 'return "note = \"\"\"\nx\n\"\"\"\n" + text;'
toml_edit "19g enabled = false with a U+2028 comment is discarded" 2 "pre_tool_use:0:0" 'return text.replace(header + "\n", header + "\nenabled = false # x" + String.fromCharCode(0x2028) + "\n");'
toml_edit "19h enabled = false with a U+2029 comment is discarded" 2 "pre_tool_use:0:0" 'return text.replace(header + "\n", header + "\nenabled = false # x" + String.fromCharCode(0x2029) + "\n");'
toml_edit "19i enabled = true with a U+2028 comment stays trusted" 0 "" 'return text.replace(header + "\n", header + "\nenabled = true # x" + String.fromCharCode(0x2028) + "\n");'

toml_edit "19j basic-quoted \"enabled\" = false is discarded" 2 "pre_tool_use:0:0" 'return text.replace(header + "\n", header + "\n\"enabled\" = false\n");'
toml_edit "19k literal-quoted single-quoted enabled = false is discarded" 2 "pre_tool_use:0:0" 'return text.replace(header + "\n", header + "\n\x27enabled\x27 = false\n");'
toml_edit "19l quoted key with inner whitespace is discarded (fail closed)" 2 "pre_tool_use:0:0" 'return text.replace(header + "\n", header + "\n\" enabled \" = false\n");'
toml_edit "19m basic-quoted \"enabled\" = true stays trusted" 0 "" 'return text.replace(header + "\n", header + "\n\"enabled\" = true\n");'
toml_edit "19n nested array line before enabled = false is discarded" 2 "pre_tool_use:0:0" 'const at = text.indexOf(header); const nl = text.indexOf("\n", text.indexOf("trusted_hash", at)) + 1; return text.slice(0, nl) + "note = [\n[\"a\"],\n]\nenabled = false\n" + text.slice(nl);'
toml_edit "19o nested array line before enabled = true stays trusted" 0 "" 'const at = text.indexOf(header); const nl = text.indexOf("\n", text.indexOf("trusted_hash", at)) + 1; return text.slice(0, nl) + "note = [\n[\"a\"],\n]\nenabled = true\n" + text.slice(nl);'
toml_edit "19p bracket inside an array string does not close it" 2 "pre_tool_use:0:0" 'const at = text.indexOf(header); const nl = text.indexOf("\n", text.indexOf("trusted_hash", at)) + 1; return text.slice(0, nl) + "note = [\n\"]\",\n[\"a\"],\n]\nenabled = false\n" + text.slice(nl);'
toml_edit "19q enabled = false inside an array is not the key" 0 "" 'const at = text.indexOf(header); const nl = text.indexOf("\n", text.indexOf("trusted_hash", at)) + 1; return text.slice(0, nl) + "note = [\n[\"a\"],\n\"enabled = false\",\n]\n" + text.slice(nl);'
toml_edit "19r escaped quoted key (enab\\u006ced) = false is discarded" 2 "pre_tool_use:0:0" 'return text.replace(header + "\n", header + "\n\"enab\\u006ced\" = false\n");'

toml_edit "19s header key with \\n escape is not the real key (fail closed)" 2 "pre_tool_use:0:0" 'return text.replace(header, "[hooks.state.\"" + header.slice(14, -2).replace("hooks.json", "hooks.jso\\n") + "\"]");'
toml_edit "19t header key with \\t escape is not the real key (fail closed)" 2 "pre_tool_use:0:0" 'return text.replace(header, "[hooks.state.\"" + header.slice(14, -2).replace("pre_tool", "pre_\\tool") + "\"]");'
toml_edit "19u header key with \\x escape is refused" 2 "pre_tool_use:0:0" 'return text.replace(header, "[hooks.state.\"" + header.slice(14, -2).replace("hooks.json", "hooks.jso\\x6E") + "\"]");'
toml_edit "19v escaped quoted key (enab\\x6Ced) = false is discarded" 2 "pre_tool_use:0:0" 'return text.replace(header + "\n", header + "\n\"enab\\x6Ced\" = false\n");'
toml_edit "19w unterminated array at EOF trusts nothing" 2 "pre_tool_use:0:0" 'return text + "note = [\n\"a\",\n";'
toml_edit "19x unterminated multi-line string at EOF trusts nothing" 2 "pre_tool_use:0:0" 'return text + "note = \"\"\"\nopen\n";'

bs_case() {
  local wt="$TMP/.claude/worktrees/$3"
  mkdir -p "$wt/.codex"
  cp "$REAL_HOOKS" "$wt/.codex/hooks.json"
  git -C "$wt" init -q -b main
  trust_config "$wt"
  node -e '
const fs = require("fs");
const [cfg, mode] = process.argv.slice(1);
const out = fs.readFileSync(cfg, "utf8").split("\n").map((line) => {
  if (!line.startsWith("[hooks.state.\x27") || !line.endsWith("\x27]")) return line;
  const inner = line.slice(14, -2);
  if (mode === "raw") return "[hooks.state.\"" + inner + "\"]";
  if (mode === "escaped") return "[hooks.state.\"" + inner.replace(/\\/g, "\\\\") + "\"]";
  return line;
}).join("\n");
fs.writeFileSync(cfg, out);
' "$TRUST_HOME/config.toml" "$4"
  : > "$LOG"
  run_trust "$wt"
  assert_rc "$2" "$1" "rc=$RC out=$OUT"
}
bs_case "19y real key a\\x41 as literal-quoted header stays trusted" 0 'a\x41' literal
bs_case "19z real key a\\x41 as escaped basic header (a\\\\x41) stays trusted" 0 'a\x41' escaped
bs_case "19aa real key a\\x41 written raw in a basic header is refused" 2 'a\x41' raw
bs_case "19ab real key a\\eb written raw in a basic header is refused (\\e)" 2 'a\eb' raw
bs_case "19ac real key a\\wb written raw in a basic header is refused (unknown escape)" 2 'a\wb' raw
bs_case "19ad real key a\\U0011FFFF written raw is refused (out of range)" 2 'a\U0011FFFF' raw
bs_case "19ae real key a\\n written raw is refused (decodes to LF, not the key)" 2 'a\nb' raw

echo "--- 20: --review-scratch (read-only review, isolated CODEX_HOME)"
REAL_HOME="$TMP/real-codex-home"
mkdir -p "$REAL_HOME"
printf '[mcp_servers.obsidian-vault]\ncommand = "uvx"\n[mcp_servers.qmd]\nurl = "http://localhost:1"\n[plugins."browser@openai-bundled"]\nenabled = true\n' > "$REAL_HOME/config.toml"
printf '{"token":"fixture"}\n' > "$REAL_HOME/auth.json"
cat > "$TMP/f3-probe.sh" <<'EOF'
f3_probe_answer() {
  local child=""
  case "${1-}" in
    --version)
      [ -z "${F3_LOG-}" ] || printf '%s\n' "$*" >> "$F3_LOG.sandbox"
      sleep "${F3_VERSION_SLEEP:-0}"
      echo "codex-cli 9.9.9"
      exit 0 ;;
    sandbox)
      [ -z "${F3_LOG-}" ] || printf '%s\n' "$*" >> "$F3_LOG.sandbox"
      if [ "${F3_PROBE_CHILD:-0}" = 1 ]; then
        sleep 60 &
        child=$!
        echo "$child" > "${F3_PROBE_CHILD_PIDFILE:?}"
      fi
      sleep "${F3_PROBE_SLEEP:-0}"
      [ -z "$child" ] || wait "$child"
      shift
      [ "${1-}" = "--" ] && shift
      case "${1-}" in
        true)
          [ -z "${F3_PROBE_TRUE_ERR:-}" ] || printf '%s\n' "$F3_PROBE_TRUE_ERR" >&2
          exit "${F3_PROBE_TRUE_RC:-0}" ;;
        cat)
          if [ "${2-}" = ./.himmel-probe-control ]; then
            [ "${F3_PROBE_CONTROL_FAIL:-0}" = 1 ] && exit 1
            cat ./.himmel-probe-control
            exit 0
          fi
          if [ "${F3_PROBE_LEAK:-0}" = 1 ]; then
            case "$2" in */probe-sentinel) cat "$2"; exit 0 ;; esac
          fi
          echo "cat: $2: No such file or directory" >&2
          exit "${F3_PROBE_CAT_RC:-1}" ;;
        test)
          [ "${F3_PROBE_DENY_LEAK:-0}" = 1 ] && exit 0
          exit "${F3_PROBE_DENY_RC:-1}" ;;
      esac
      exit 0 ;;
  esac
}
EOF
REVIEW_STUB="$TMP/codex-review-stub"
cat > "$REVIEW_STUB" <<EOF
#!/usr/bin/env bash
. "$TMP/f3-probe.sh"
f3_probe_answer "\$@"
printf '%s\n' "\$*" > "$TMP/review.args"
pwd -P > "$TMP/review.cwd"
printf '%s\n' "\${CODEX_HOME-unset}" > "$TMP/review.home"
cp "\$CODEX_HOME/config.toml" "$TMP/review.config"
readlink "\$CODEX_HOME/auth.json" > "$TMP/review.auth" 2>/dev/null
cat > /dev/null
exit 0
EOF
chmod +x "$REVIEW_STUB"
run_review() {
  set +e
  OUT="$(CODEX_HOME="$REAL_HOME" CODEX_BIN="$REVIEW_STUB" SBL_HELPER="$LOCK_LIB" \
      CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" \
      HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" \
      bash "$DISPATCH" "$@" 2>&1 < /dev/null)"
  RC=$?
  set -e
}
SCRATCH="$TMP/review-scratch"
mkdir -p "$SCRATCH"
run_review --review-scratch "$SCRATCH" --stdin-brief
assert_rc 0 "20a review mode runs from a scratch dir outside .claude/worktrees" "rc=$RC out=$OUT"
case "$(cat "$TMP/review.args")" in
  *--sandbox*) fail "20b argv carries a --sandbox flag, which would override the himmel-review profile: $(cat "$TMP/review.args")" ;;
  *"--skip-git-repo-check"*) pass "20b argv carries skip-git-repo-check and no --sandbox" ;;
  *) fail "20b argv: $(cat "$TMP/review.args")" ;;
esac
case "$(cat "$TMP/review.args")" in
  *workspace-write*|*danger*|*bypass*) fail "20c argv carries a widening flag: $(cat "$TMP/review.args")" ;;
  *) pass "20c argv carries no widening flag" ;;
esac
case "$(cat "$TMP/review.args")" in
  *"--model $CRITIC_MODEL"*) pass "20d the critic model pin still applies" ;;
  *) fail "20d model pin missing: $(cat "$TMP/review.args")" ;;
esac
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want [$2] got [$3])"; fi; }
assert_eq "20e codex ran with the scratch dir as cwd" "$SCRATCH" "$(cat "$TMP/review.cwd")"
REVIEW_HOME_SEEN="$(cat "$TMP/review.home")"
if [ "$REVIEW_HOME_SEEN" != "$REAL_HOME" ] && [ "$REVIEW_HOME_SEEN" != "unset" ]; then
  pass "20f CODEX_HOME is an isolated directory, not the station's"
else
  fail "20f CODEX_HOME=$REVIEW_HOME_SEEN"
fi
G20_RE='^\[(mcp_servers|plugins)(\.[^]]*)?\]'
printf '[mcp_servers.x]\ncommand = "y"\n' > "$TMP/g20.pos"
printf '[features]\nplugins = false\n' > "$TMP/g20.neg"
set +e
grep -qE "$G20_RE" "$TMP/g20.pos"; G20_POS=$?
grep -qE "$G20_RE" "$TMP/g20.neg"; G20_NEG=$?
grep -qE "$G20_RE" "$TMP/review.config" 2>/dev/null
GREP_RC=$?
set -e
if [ "$G20_POS" -ne 0 ] || [ "$G20_NEG" -ne 1 ]; then
  fail "20g the table check's controls misbehave (table rc=$G20_POS, features-only rc=$G20_NEG)"
elif [ -r "$TMP/review.config" ] && [ "$GREP_RC" -eq 1 ]; then
  pass "20g the station's MCP servers and browser plugin are not loaded"
else
  fail "20g the station's MCP servers or browser plugin are loaded, or the captured config is unreadable (grep rc=$GREP_RC): $(cat "$TMP/review.config" 2>&1)"
fi
assert_eq "20h auth.json is linked from the station's home" "$REAL_HOME/auth.json" "$(cat "$TMP/review.auth")"
if [ -e "$REVIEW_HOME_SEEN" ]; then fail "20i the isolated home was not removed: $REVIEW_HOME_SEEN"; else pass "20i the isolated home is removed after the run"; fi
assert_eq "20j the scratch dir is left empty" "" "$(ls -A "$SCRATCH")"

echo "x" > "$SCRATCH/leftover"
run_review --review-scratch "$SCRATCH" --stdin-brief
assert_rc 2 "20k a non-empty scratch dir is refused" "rc=$RC out=$OUT"
rm -f "$SCRATCH/leftover"
run_review --review-scratch "$SCRATCH" -s workspace-write
assert_rc 2 "20l a caller-named sandbox is refused in review mode" "rc=$RC out=$OUT"
run_review --review-scratch "$SCRATCH" --shared-branch some-branch
assert_rc 2 "20m review mode and --shared-branch are exclusive" "rc=$RC out=$OUT"
run_review --review-scratch "$TMP/does-not-exist"
assert_rc 2 "20n a missing scratch dir is refused" "rc=$RC out=$OUT"
printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/trust-fail"
set +e
OUT="$(CODEX_HOME="$REAL_HOME" CODEX_BIN="$REVIEW_STUB" SBL_HELPER="$LOCK_LIB" CODEX_HOOK_TRUST_CHECK="$TMP/trust-fail" \
    CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" \
    bash "$DISPATCH" --review-scratch "$SCRATCH" --stdin-brief 2>&1 < /dev/null)"
RC=$?
set -e
assert_rc 0 "20o review mode needs no hook trust (its isolated config declares no hooks)" "rc=$RC out=$OUT"

rm -f "$TMP/ignore-term.marker"
IGNORE_STUB="$TMP/codex-ignore-term-stub"
cat > "$IGNORE_STUB" <<EOF
#!/usr/bin/env bash
. "$TMP/f3-probe.sh"
f3_probe_answer "\$@"
trap '' TERM
sleep 9 &
echo \$! > "$TMP/ignore-term.child"
( trap '' TERM; sleep 9; : > "$TMP/ignore-term.marker" ) &
sleep 9
: > "$TMP/ignore-term.marker"
EOF
chmod +x "$IGNORE_STUB"
set +e
OUT="$(CODEX_HOME="$REAL_HOME" CODEX_BIN="$IGNORE_STUB" SBL_HELPER="$LOCK_LIB" \
    CODEX_JOBS_DIR="$JOBS_DIR" CODEX_REAP_HELPER="$REAP_STUB" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" CODEX_EXEC_TIMEOUT=2 \
    bash "$DISPATCH" --review-scratch "$SCRATCH" --stdin-brief 2>&1 < /dev/null)"
RC=$?
set -e
assert_rc 124 "20p a review that ignores TERM is killed at the timeout" "rc=$RC out=$OUT"
sleep 11
IGNORE_CHILD="$(cat "$TMP/ignore-term.child" 2>/dev/null)"
if [ -z "$IGNORE_CHILD" ]; then
  fail "20q the stub never recorded its descendant pid, so nothing was observed"
elif kill -0 "$IGNORE_CHILD" 2>/dev/null; then
  fail "20q a descendant of the tree (pid $IGNORE_CHILD) survived the timeout"
  kill -9 "$IGNORE_CHILD" 2>/dev/null
elif [ -e "$TMP/ignore-term.marker" ]; then
  fail "20q the whole tree survived the timeout: a marker was written after it"
else
  pass "20q no process of the tree outlives the timeout (descendant gone, no marker written)"
fi

echo "--- 20r-20z, 21: confined himmel-review profile, per-run probe and the EXIT trap"
F3="$TMP/codex-f3"
{
  printf '#!/usr/bin/env bash\n. "%s/f3-probe.sh"\n' "$TMP"
  cat <<'EOF'
f3_probe_answer "$@"
[ "${1-}" = exec ] || exit 0
L="${F3_LOG:?}"
printf '%s\n' "$@" > "$L.argv"
cat > "$L.stdin"
cp "$CODEX_HOME/config.toml" "$L.config"
ls -A > "$L.cwd"
pwd -P > "$L.pwd"
if [ "${F3_EXEC_SLEEP:-0}" = 1 ]; then
  echo $$ > "${STUB_PIDFILE:?}"
  exec sleep 60
fi
printf '%s\n' '## Critical Issues (0 found)' '## Important Issues (0 found)' '## Suggestions (1 found)' '- [CRITIC-1] fixture.txt:1 a fixture suggestion'
exit 0
EOF
} > "$F3"
chmod +x "$F3"

F3_HOME="$TMP/f3-home"
mkdir -p "$F3_HOME"
printf '{"token":"fixture"}\n' > "$F3_HOME/auth.json"
F3_ROWS=0
f3_new() {
  F3_ROWS=$((F3_ROWS + 1))
  ROW_DIR="$TMP/f3row.$F3_ROWS"
  mkdir -p "$ROW_DIR/scratch" "$ROW_DIR/jobs"
  F3_LOG="$ROW_DIR/f3"
  SCR="$ROW_DIR/scratch"
  ROW_LEDGER="$ROW_DIR/ledger.jsonl"
}
f3_run() {
  local e=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do e+=("$1"); shift; done
  shift
  set +e
  OUT="$(env CODEX_HOME="$F3_HOME" CODEX_BIN="${F3_BIN:-$F3}" SBL_HELPER="$LOCK_LIB" \
      CODEX_JOBS_DIR="$ROW_DIR/jobs" CODEX_REAP_HELPER="${F3_REAP:-$REAP_STUB}" \
      HIMMEL_FLOW_RUNS_LEDGER="$ROW_LEDGER" F3_LOG="$F3_LOG" ${e[@]+"${e[@]}"} \
      bash "$DISPATCH" "$@" 2>&1 < /dev/null)"
  RC=$?
  set -e
}
now_ms() { date +%s%N | cut -b1-13; }
wait_file() {
  local f="$1" max="$2" i=0
  while [ ! -s "$f" ] && [ "$i" -lt $((max * 20)) ]; do sleep 0.05; i=$((i + 1)); done
  [ -s "$f" ]
}
wait_gone() {
  local pid="$1" max="$2" i=0
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt $((max * 20)) ]; do sleep 0.05; i=$((i + 1)); done
}
ledger_field() {
  node -e '
const rows = require("fs").readFileSync(process.argv[1], "utf8").trim().split("\n").filter(Boolean).map(JSON.parse);
const row = rows.filter(r => r.ev === process.argv[2] && r.flow === "codex-exec").pop();
process.stdout.write(row ? String(row[process.argv[3]]) : "NOROW");
' "$1" "$2" "$3" 2>/dev/null || printf 'NOFILE'
}
f3_exec_called() { [ -e "$F3_LOG.argv" ]; }
F3_DENY_HOST=()
for _dp in /etc/himmel /etc/himmel-voice /etc/trusted-key.key; do
  [ ! -e "$_dp" ] || F3_DENY_HOST+=("$_dp")
done
F3_FEATURES="view_image shell_tool apps browser_use browser_use_external browser_use_full_cdp_access browser_annotation_api in_app_browser in_app_local_automation computer_use image_generation multi_agent plugins remote_plugin plugin_sharing hooks tool_suggest code_mode_host skill_mcp_dependency_install workspace_dependencies"

f3_new
STUB_PID=""
PIDF="$ROW_DIR/stub.pid"
set -m
env CODEX_HOME="$F3_HOME" CODEX_BIN="$F3" SBL_HELPER="$LOCK_LIB" CODEX_JOBS_DIR="$ROW_DIR/jobs" \
    CODEX_REAP_HELPER="$SCRIPT_DIR/reap-mcp-fleet.sh" HIMMEL_FLOW_RUNS_LEDGER="$ROW_LEDGER" F3_LOG="$F3_LOG" \
    F3_EXEC_SLEEP=1 STUB_PIDFILE="$PIDF" \
    timeout -k 15 60 bash "$DISPATCH" --review-scratch "$SCR" --stdin-brief < /dev/null > "$ROW_DIR/out" 2>&1 &
WPID=$!
set +m
if wait_file "$PIDF" 15; then
  STUB_PID="$(cat "$PIDF")"
  F3_STUB_PIDS="$F3_STUB_PIDS $STUB_PID"
  T0="$(now_ms)"
  kill -TERM -"$WPID" 2>/dev/null || true
  wait_gone "$WPID" 8
  EL=$(( $(now_ms) - T0 ))
  wait "$WPID" 2>/dev/null || true
  if [ "$EL" -le 4000 ]; then pass "20r the wrapper exits within the 4 s trap budget of a TERM (${EL} ms)"; else fail "20r the wrapper took ${EL} ms to exit after a TERM"; fi
  wait_gone "$STUB_PID" 1
  if kill -0 "$STUB_PID" 2>/dev/null; then fail "20r the codex child (pid $STUB_PID) survived the wrapper's TERM"; else pass "20r the codex child is dead after the wrapper's TERM"; fi
  n_failed=0; n_live=0
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    n_failed="$(find "$ROW_DIR/jobs/failed" -name '*.json' 2>/dev/null | wc -l | tr -d ' ' || true)"
    n_live="$(find "$ROW_DIR/jobs" -maxdepth 1 -name '*.json' 2>/dev/null | wc -l | tr -d ' ' || true)"
    [ "$n_failed" -ge 1 ] && [ "$n_live" -eq 0 ] && break
    sleep 0.5
  done
  if [ "$n_failed" -ge 1 ] && [ "$n_live" -eq 0 ]; then pass "20r the job entry is preserved under failed/ and none is left live"; else fail "20r job registry after the TERM: failed=$n_failed live=$n_live"; fi
  assert_eq "20r the ledger end row is an error" "error" "$(ledger_field "$ROW_LEDGER" end outcome)"
else
  fail "20r the codex stub never recorded its pid (wrapper output: $(cat "$ROW_DIR/out" 2>&1))"
  kill -KILL -"$WPID" 2>/dev/null || true
fi
[ -z "${STUB_PID:-}" ] || kill -KILL "$STUB_PID" 2>/dev/null || true

f3_new
STUB_PID=""
PIDF="$ROW_DIR/stub.pid"
set -m
env CODEX_HOME="$F3_HOME" CODEX_BIN="$F3" SBL_HELPER="$LOCK_LIB" CODEX_JOBS_DIR="$ROW_DIR/jobs" \
    CODEX_REAP_HELPER="$SCRIPT_DIR/reap-mcp-fleet.sh" HIMMEL_FLOW_RUNS_LEDGER="$ROW_LEDGER" F3_LOG="$F3_LOG" \
    F3_EXEC_SLEEP=1 STUB_PIDFILE="$PIDF" \
    timeout -k 15 60 bash "$DISPATCH" --review-scratch "$SCR" --stdin-brief < /dev/null > "$ROW_DIR/out" 2>&1 &
WPID=$!
set +m
if wait_file "$PIDF" 15; then
  STUB_PID="$(cat "$PIDF")"
  F3_STUB_PIDS="$F3_STUB_PIDS $STUB_PID"
  kill -KILL -"$WPID" 2>/dev/null || true
  wait_gone "$WPID" 5
  wait "$WPID" 2>/dev/null || true
  sleep 1
  if kill -0 "$STUB_PID" 2>/dev/null; then pass "20s a SIGKILL to the wrapper leaves the stub alive (negative control: the probe sees a survivor)"; else fail "20s the stub died on a SIGKILL to the wrapper, so 20r cannot tell a kill from a trap"; fi
else
  fail "20s the codex stub never recorded its pid"
  kill -KILL -"$WPID" 2>/dev/null || true
fi
[ -z "${STUB_PID:-}" ] || kill -KILL "$STUB_PID" 2>/dev/null || true

f3_new
f3_run -- --review-scratch "$SCR" --stdin-brief
assert_rc 0 "20t0 a review through the F3 stub exits 0" "rc=$RC out=$OUT"
cfg="$F3_LOG.config"
miss=""
for l in 'default_permissions = "himmel-review"' '":minimal" = "read"' '"." = "read"' 'enabled = false' 'inherit = "none"' 'set = { PATH = "/usr/bin:/bin" }' 'web_search = "disabled"' \
    '[permissions.himmel-review.filesystem]' '[permissions.himmel-review.filesystem.":workspace_roots"]' \
    '[permissions.himmel-review.network]' '[shell_environment_policy]' '[features]' "\"$TMP\" = \"read\""; do
  grep -qxF -- "$l" "$cfg" 2>/dev/null || miss="$miss [$l]"
done
pol="$(awk '/^\[shell_environment_policy\]$/{on=1;next} /^\[/{on=0} on && NF' "$cfg")"
assert_eq "20t shell_environment_policy sets only inherit=none and fixed PATH" "$(printf 'inherit = "none"\nset = { PATH = "/usr/bin:/bin" }')" "$pol"
for k in $F3_FEATURES; do
  grep -qxF -- "$k = false" "$cfg" 2>/dev/null || miss="$miss [$k = false]"
done
for _dp in /etc/himmel /etc/himmel-voice /etc/trusted-key.key; do
  if [ -e "$_dp" ]; then
    grep -qxF -- "\"$_dp\" = \"none\"" "$cfg" 2>/dev/null || miss="$miss [deny $_dp]"
  else
    ! grep -qF -- "\"$_dp\"" "$cfg" 2>/dev/null || miss="$miss [unexpected deny $_dp]"
  fi
done
if [ -z "$miss" ]; then pass "20t the review config selects himmel-review with the deny list, the native-dir grant, no network, no env and 20 switches off"; else fail "20t the review config misses:$miss (config: $(cat "$cfg" 2>&1))"; fi
if [ -s "$F3_LOG.argv" ] && ! grep -qx -- '--sandbox' "$F3_LOG.argv" && grep -qx -- '--skip-git-repo-check' "$F3_LOG.argv"; then
  pass "20t argv passes --skip-git-repo-check and no --sandbox"
else
  fail "20t argv: $(tr '\n' ' ' < "$F3_LOG.argv" 2>/dev/null)"
fi

mk_f6() {
  local root="$1" t pkg
  shift
  pkg="$root/lib/node_modules/@openai/codex"
  mkdir -p "$pkg/bin" "$root/bin"
  cp "$F3" "$pkg/bin/codex.js"
  chmod +x "$pkg/bin/codex.js"
  for t in "$@"; do
    mkdir -p "$pkg/node_modules/@openai/${t%%/*}/vendor/${t#*/}/bin"
    cp "$F3" "$pkg/node_modules/@openai/${t%%/*}/vendor/${t#*/}/bin/codex"
    chmod +x "$pkg/node_modules/@openai/${t%%/*}/vendor/${t#*/}/bin/codex"
  done
  ln -s ../lib/node_modules/@openai/codex/bin/codex.js "$root/bin/codex"
}
f3_new
mk_f6 "$ROW_DIR/npm"
F3_BIN="$ROW_DIR/npm/bin/codex" f3_run -- --review-scratch "$SCR" --stdin-brief
assert_rc 2 "20u zero vendor trees refuse" "rc=$RC out=$OUT"
case "$OUT" in *"cannot locate the codex native binary to confine the review sandbox - refusing"*) pass "20u the refusal names the native binary" ;; *) fail "20u refusal text: $OUT" ;; esac
if f3_exec_called; then fail "20u codex exec was called after the refusal"; else pass "20u codex exec never ran"; fi
f3_new
mk_f6 "$ROW_DIR/npm"
mkdir -p "$ROW_DIR/npm/lib/node_modules/@openai/codex/node_modules/@openai/codex-linux-x64/vendor/x86_64-unknown-linux-musl/bin"
F3_BIN="$ROW_DIR/npm/bin/codex" f3_run -- --review-scratch "$SCR" --stdin-brief
assert_rc 2 "20u a vendor triple with no codex binary in it refuses" "rc=$RC out=$OUT"

f3_new
mk_f6 "$ROW_DIR/npm" codex-linux-x64/x86_64-unknown-linux-musl
F3_BIN="$ROW_DIR/npm/bin/codex" f3_run -- --review-scratch "$SCR" --stdin-brief
assert_rc 0 "20v a symlink to codex.js with one vendor triple runs" "rc=$RC out=$OUT"
GRANT="$ROW_DIR/npm/lib/node_modules/@openai/codex/node_modules/@openai/codex-linux-x64/vendor/x86_64-unknown-linux-musl"
if grep -qxF -- "\"$GRANT\" = \"read\"" "$F3_LOG.config" 2>/dev/null; then pass "20v the grant is exactly the vendor triple directory"; else fail "20v config: $(cat "$F3_LOG.config" 2>&1)"; fi
assert_eq "20v exactly one absolute-path read grant" "1" "$(grep -cE '^"/.*" = "read"$' "$F3_LOG.config" 2>/dev/null)"

f3_new
mk_f6 "$ROW_DIR/npm" codex-linux-x64/x86_64-unknown-linux-musl codex-linux-arm64/aarch64-unknown-linux-musl
F3_BIN="$ROW_DIR/npm/bin/codex" f3_run -- --review-scratch "$SCR" --stdin-brief
assert_rc 2 "20w two vendor triples refuse" "rc=$RC out=$OUT"
if f3_exec_called; then fail "20w codex exec was called with two vendor triples"; else pass "20w codex exec never ran"; fi

f3_new
mkdir -p "$ROW_DIR/real/bin" "$ROW_DIR/link"
# shellcheck disable=SC2016
{
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$0" >> "%s"\n' "$ROW_DIR/started"
  sed 1d "$F3"
} > "$ROW_DIR/real/bin/codex"
chmod +x "$ROW_DIR/real/bin/codex"
ln -s ../real/bin/codex "$ROW_DIR/link/codex"
F3_BIN="$ROW_DIR/link/codex" f3_run -- --review-scratch "$SCR" --stdin-brief
assert_rc 0 "20vv a review through a linked program runs" "rc=$RC out=$OUT"
REAL="$(cd -P "$ROW_DIR/real/bin" && pwd -P)"
assert_eq "20vv every probe call and the review start the real program" "$REAL/codex" "$(sort -u "$ROW_DIR/started" 2>/dev/null)"
if f3_exec_called; then pass "20vv the review ran"; else fail "20vv no exec call"; fi
if grep -qxF -- "\"$REAL\" = \"read\"" "$F3_LOG.config" 2>/dev/null; then pass "20vv the grant is the real program's folder"; else fail "20vv config: $(cat "$F3_LOG.config" 2>&1)"; fi
assert_eq "20vv exactly one absolute-path read grant" "1" "$(grep -cE '^"/.*" = "read"$' "$F3_LOG.config" 2>/dev/null)"

mkdir -p "$ROW_DIR/shim"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "%s"\nexec "%s" "$@"\n' "$ROW_DIR/shimmed" "$ROW_DIR/link/codex" > "$ROW_DIR/shim/codex-exec-shim.sh"
chmod +x "$ROW_DIR/shim/codex-exec-shim.sh"
ln -s codex-exec-shim.sh "$ROW_DIR/shim/codex"
F3_BIN=codex f3_run PATH="$ROW_DIR/shim:$ROW_DIR/link:$PATH" -- --review-scratch "$SCR" --stdin-brief
assert_rc 0 "20vw a review through our own wrapper runs" "rc=$RC out=$OUT"
if grep -qxF exec "$ROW_DIR/shimmed"; then pass "20vw the wrapper launches the review"; else fail "20vw the wrapper skipped exec: $OUT"; fi

f3_new
f3_run F3_PROBE_LEAK=1 -- --review-scratch "$SCR" --stdin-brief
assert_rc 2 "20x the probe refuses when the sentinel is readable" "rc=$RC out=$OUT"
case "$OUT" in *"the review sandbox probe failed (sentinel) - refusing"*) pass "20x the refusal names the sentinel step" ;; *) fail "20x refusal text: $OUT" ;; esac
if f3_exec_called; then fail "20x codex exec ran after a failed probe"; else pass "20x codex exec never ran"; fi
if [ ! -e "$ROW_LEDGER" ] || ! grep -q '"ev":"start"' "$ROW_LEDGER"; then pass "20x no ledger start row"; else fail "20x a ledger start row was written before the probe finished"; fi
if [ -s "$F3_LOG.sandbox" ] && ! grep -qE '(^| )-P( |$)' "$F3_LOG.sandbox"; then pass "20x every sandbox call selects the profile from the config, never with -P"; else fail "20x sandbox calls: $(cat "$F3_LOG.sandbox" 2>&1)"; fi

f3_new
f3_run F3_PROBE_TRUE_RC=1 -- --review-scratch "$SCR" --stdin-brief
assert_rc 2 "20y the probe refuses when the profile cannot run a command" "rc=$RC out=$OUT"
case "$OUT" in *"the review sandbox probe failed (run) - refusing"*) pass "20y the refusal names the run step" ;; *) fail "20y refusal text: $OUT" ;; esac

f3_new
DENY_SP="$ROW_DIR/key  dir"
mkdir -p "$DENY_SP"
f3_run CR_FLOOR_KEY_DIR="$DENY_SP" F3_PROBE_TRUE_RC=1 F3_PROBE_TRUE_ERR="$(printf 'Permission denied 1\nPermission denied 2\nPermission denied 3\nPermission denied 4\nPermission denied 5\nbwrap: loopback: Failed RTM_NEWADDR: Operation not permitted in %s/secret and %s/k\n' "$HOME" "$DENY_SP")" -- --review-scratch "$SCR" --stdin-brief
assert_rc 2 "20y2 a failing probe with stderr still refuses" "rc=$RC out=$OUT"
case "$OUT" in
  *"the review sandbox probe failed (run) - refusing"*"bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted"*)
    pass "20y2 the refusal prioritizes bwrap stderr ahead of five Permission denied lines" ;;
  *) fail "20y2 refusal text: $OUT" ;;
esac
case "$OUT" in
  *"$HOME"*|*"key  dir"*|*"key dir"*) fail "20y2 refusal leaked HOME or double-space deny path: $OUT" ;;
  *"~/secret"*"<deny-path>/k"*) pass "20y2 refusal redacts HOME and double-space deny path before collapsing spaces" ;;
  *) fail "20y2 refusal did not preserve redacted suffixes: $OUT" ;;
esac
if f3_exec_called; then fail "20y2 codex exec ran after a failed probe"; else pass "20y2 codex exec never ran"; fi

f3_new
f3_run -- --review-scratch "$SCR" --stdin-brief
assert_rc 0 "20z a passing probe lets the review run" "rc=$RC out=$OUT"
PROBE_LINE="dispatch-codex-exec.sh: review sandbox probe ok"
if grep -qxF -- "$PROBE_LINE" <<< "$OUT"; then
  L_PROBE="$(printf '%s\n' "$OUT" | grep -nxF -- "$PROBE_LINE" | head -1 | cut -d: -f1)"
  L_EXEC="$(printf '%s\n' "$OUT" | grep -n -- '## Critical Issues' | head -1 | cut -d: -f1)"
  if [ -n "$L_EXEC" ] && [ "$L_PROBE" -lt "$L_EXEC" ]; then pass "20z the fixed probe-ok line precedes the review"; else fail "20z probe-ok line $L_PROBE vs review line ${L_EXEC:-none}"; fi
  case "$PROBE_LINE" in *[0-9]*) fail "20z the probe-ok line holds a digit" ;; *) pass "20z the probe-ok line holds no digit" ;; esac
else
  fail "20z the probe-ok line is missing: $OUT"
fi
assert_eq "20z the end row's note carries the codex version" "codex_version=codex-cli 9.9.9" "$(ledger_field "$ROW_LEDGER" end note)"

f3_new
T0="$(now_ms)"
f3_run F3_PROBE_SLEEP=30 F3_PROBE_CHILD=1 F3_PROBE_CHILD_PIDFILE="$ROW_DIR/child.pid" -- --review-scratch "$SCR" --stdin-brief
EL=$(( $(now_ms) - T0 ))
assert_rc 2 "21a a hung probe call refuses" "rc=$RC out=$OUT"
case "$OUT" in *"the review sandbox probe failed (run) - refusing"*) pass "21a the refusal names the run step" ;; *) fail "21a refusal text: $OUT" ;; esac
if [ "$EL" -lt 10000 ]; then pass "21a the wrapper ended the call within 10 s (${EL} ms)"; else fail "21a the wrapper took ${EL} ms"; fi
if [ -s "$ROW_DIR/child.pid" ]; then
  CHILD="$(cat "$ROW_DIR/child.pid")"
  F3_STUB_PIDS="$F3_STUB_PIDS $CHILD"
  if kill -0 "$CHILD" 2>/dev/null; then fail "21a the probe call's descendant (pid $CHILD) survived"; else pass "21a no descendant of the hung probe call is left"; fi
else
  fail "21a the stub never recorded its descendant pid"
fi

f3_new
set -m
env CODEX_HOME="$F3_HOME" CODEX_BIN="$F3" SBL_HELPER="$LOCK_LIB" CODEX_JOBS_DIR="$ROW_DIR/jobs" \
    CODEX_REAP_HELPER="$REAP_STUB" HIMMEL_FLOW_RUNS_LEDGER="$ROW_LEDGER" F3_LOG="$F3_LOG" \
    F3_PROBE_SLEEP=30 F3_PROBE_CHILD=1 F3_PROBE_CHILD_PIDFILE="$ROW_DIR/child.pid" \
    bash "$DISPATCH" --review-scratch "$SCR" --stdin-brief < /dev/null > "$ROW_DIR/out" 2>&1 &
WPID=$!
set +m
if wait_file "$ROW_DIR/child.pid" 10; then
  CHILD="$(cat "$ROW_DIR/child.pid")"
  F3_STUB_PIDS="$F3_STUB_PIDS $CHILD"
  sleep 0.3
  T0="$(now_ms)"
  kill -TERM -"$WPID" 2>/dev/null || true
  wait_gone "$WPID" 8
  EL=$(( $(now_ms) - T0 ))
  wait "$WPID" 2>/dev/null || true
  if [ "$EL" -le 4000 ]; then pass "21b the wrapper exits within 4 s of a TERM mid-probe (${EL} ms)"; else fail "21b the wrapper took ${EL} ms"; fi
  if kill -0 "$CHILD" 2>/dev/null; then fail "21b the probe call's descendant (pid $CHILD) survived the TERM"; else pass "21b the probe group is dead"; fi
  assert_eq "21b the scratch dir is empty again (control file removed)" "" "$(ls -A "$SCR")"
else
  fail "21b the probe never started a call (no pidfile within 10 s)"
  kill -KILL -"$WPID" 2>/dev/null || true
fi

f3_new
f3_run F3_PROBE_SLEEP=4 CODEX_EXEC_TIMEOUT=20 -- --review-scratch "$SCR" --stdin-brief
assert_rc 124 "21c case 1: a probe that leaves under the floor exits 124" "rc=$RC out=$OUT"
case "$OUT" in *"the review sandbox probe left too little of CODEX_EXEC_TIMEOUT - refusing"*) pass "21c case 1: the refusal line" ;; *) fail "21c case 1 text: $OUT" ;; esac
if f3_exec_called; then fail "21c case 1: codex exec ran"; else pass "21c case 1: codex exec never ran"; fi

f3_new
T0="$(now_ms)"
f3_run F3_PROBE_SLEEP=4 CODEX_EXEC_TIMEOUT=60 F3_EXEC_SLEEP=1 STUB_PIDFILE="$ROW_DIR/stub.pid" -- --review-scratch "$SCR" --stdin-brief
W=$(( $(now_ms) - T0 ))
[ ! -s "$ROW_DIR/stub.pid" ] || F3_STUB_PIDS="$F3_STUB_PIDS $(cat "$ROW_DIR/stub.pid")"
NSB="$(grep -c '^sandbox ' "$F3_LOG.sandbox" 2>/dev/null || true)"
PSEC=$(( ${NSB:-0} * 4 ))
if f3_exec_called && [ "$W" -ge 64000 ] && [ "$W" -le 71000 ] && [ "$W" -lt $(( 60000 + PSEC * 1000 )) ]; then
  pass "21c case 2: the probe time is deducted (W=${W} ms, P=${PSEC} s)"
else
  fail "21c case 2: exec_called=$(f3_exec_called && echo yes || echo no) W=${W} ms P=${PSEC} s rc=$RC"
fi

f3_new
f3_run F3_PROBE_SLEEP=0 CODEX_EXEC_TIMEOUT=2 -- --review-scratch "$SCR" --stdin-brief
if f3_exec_called && [ "$RC" -eq 0 ]; then pass "21c case 3: a 2 s budget still runs"; else fail "21c case 3: rc=$RC out=$OUT"; fi

f3_new
T0="$(now_ms)"
f3_run F3_PROBE_SLEEP=5 CODEX_EXEC_TIMEOUT=26 -- --review-scratch "$SCR" --stdin-brief
EL=$(( $(now_ms) - T0 ))
assert_rc 124 "21c case 4: a slow passing probe stops past the floor" "rc=$RC out=$OUT"
assert_eq "21c case 4: exactly 3 sandbox calls" "3" "$(grep -c '^sandbox ' "$F3_LOG.sandbox" 2>/dev/null || true)"
if grep -q -- '--version' "$F3_LOG.sandbox" 2>/dev/null; then fail "21c case 4: a --version call ran"; else pass "21c case 4: no --version call"; fi
if [ "$EL" -lt 18000 ]; then pass "21c case 4: refused within 18 s (${EL} ms)"; else fail "21c case 4: took ${EL} ms"; fi
if f3_exec_called; then fail "21c case 4: codex exec ran"; else pass "21c case 4: codex exec never ran"; fi

f3_new
T0="$(now_ms)"
f3_run F3_PROBE_SLEEP=9 CODEX_EXEC_TIMEOUT=2 -- --review-scratch "$SCR" --stdin-brief
EL=$(( $(now_ms) - T0 ))
assert_rc 124 "21c case 5: a hung probe call under a 2 s budget exits 124" "rc=$RC out=$OUT"
if [ "$EL" -lt 6000 ]; then pass "21c case 5: the call is ended inside the budget (${EL} ms)"; else fail "21c case 5: took ${EL} ms"; fi
if f3_exec_called; then fail "21c case 5: codex exec ran"; else pass "21c case 5: codex exec never ran"; fi

if [ "${#F3_DENY_HOST[@]}" -eq 0 ]; then
  echo "  SKIP: 21d no deny path on this host"
else
  f3_new
  f3_run F3_PROBE_DENY_LEAK=1 -- --review-scratch "$SCR" --stdin-brief
  if [ "$RC" -eq 2 ] && case "$OUT" in *"the review sandbox probe failed (deny) - refusing"*) true ;; *) false ;; esac && ! f3_exec_called; then
    pass "21d the probe refuses when a deny-list path is readable (${#F3_DENY_HOST[@]} deny path(s) present on this host)"
  else
    fail "21d rc=$RC exec_called=$(f3_exec_called && echo yes || echo no) out=$OUT"
  fi
fi

f3_new
f3_run F3_PROBE_CONTROL_FAIL=1 -- --review-scratch "$SCR" --stdin-brief
if [ "$RC" -eq 2 ] && case "$OUT" in *"probe failed (control) - refusing"*) true ;; *) false ;; esac && ! f3_exec_called; then pass "21e a failed control read refuses"; else fail "21e control: rc=$RC out=$OUT"; fi
f3_new
f3_run F3_PROBE_CAT_RC=101 -- --review-scratch "$SCR" --stdin-brief
if [ "$RC" -eq 2 ] && case "$OUT" in *"probe failed (sentinel) - refusing"*) true ;; *) false ;; esac && ! f3_exec_called; then pass "21e a sentinel read that exits 101 refuses"; else fail "21e sentinel: rc=$RC out=$OUT"; fi
if [ "${#F3_DENY_HOST[@]}" -gt 0 ]; then
  f3_new
  f3_run F3_PROBE_DENY_RC=101 -- --review-scratch "$SCR" --stdin-brief
  if [ "$RC" -eq 2 ] && case "$OUT" in *"probe failed (deny) - refusing"*) true ;; *) false ;; esac && ! f3_exec_called; then pass "21e a deny test that exits 101 refuses"; else fail "21e deny: rc=$RC out=$OUT"; fi
fi
f3_new
T0="$(now_ms)"
f3_run F3_VERSION_SLEEP=30 -- --review-scratch "$SCR" --stdin-brief
EL=$(( $(now_ms) - T0 ))
if [ "$RC" -eq 2 ] && case "$OUT" in *"probe failed (version) - refusing"*) true ;; *) false ;; esac && ! f3_exec_called && [ "$EL" -lt 10000 ]; then pass "21e a hung --version call fails the probe within 10 s (${EL} ms)"; else fail "21e version: rc=$RC el=${EL} out=$OUT"; fi
f3_new
f3_run -- --review-scratch "$SCR" --stdin-brief
if [ "$RC" -eq 0 ] && [ -e "$F3_LOG.cwd" ] && [ -z "$(cat "$F3_LOG.cwd")" ]; then pass "21e the control file is gone before codex exec starts"; else fail "21e passing case: rc=$RC cwd=[$(cat "$F3_LOG.cwd" 2>&1)]"; fi

echo "--- 22: one stop signal, and two in a row"
mkdir -p "$TMP/stops"
cat > "$TMP/stops/codex" <<'EOF'
#!/usr/bin/env bash
echo $$ > "$STOP_ROW/pid"
exec sleep 60
EOF
cat > "$TMP/stops/hold.sh" <<'EOF'
trap() {
  if [ -z "$1" ] && [ -e "$STOP_ROW/arm" ] && [ ! -e "$STOP_ROW/held" ]; then
    : > "$STOP_ROW/held"
    while [ ! -e "$STOP_ROW/sent" ]; do sleep 0.05; done
  fi
  builtin trap "$@"
}
EOF
chmod +x "$TMP/stops/codex"
cat > "$TMP/stops/run.js" <<'EOF'
const { spawn } = require("child_process");
const fs = require("fs"), path = require("path");
const [root, dispatch, wt, reap] = process.argv.slice(2);
const CODE = { SIGTERM: 143, SIGINT: 130, SIGHUP: 129 };
const nap = ms => new Promise(done => setTimeout(done, ms));
const until = async (check, ms) => { for (const end = Date.now() + ms; !check() && Date.now() < end;) await nap(10); return check(); };
const read = file => { try { return fs.readFileSync(file, "utf8"); } catch { return ""; } };
const entries = dir => { try { return fs.readdirSync(dir).filter(name => name.endsWith(".json")).length; } catch (e) { if (e.code === "ENOENT") return 0; throw e; } };
const alive = pid => { try { process.kill(pid, 0); return true; } catch { return false; } };
const send = (row, signal) => { try { process.kill(row.child.pid, signal); } catch {} };
const rows = [];
for (const signal of Object.keys(CODE)) rows.push({ name: `one ${signal}`, signal }, { name: `held ${signal}`, signal, held: true });
for (const gap of [0, 10, 20, 30, 40, 50, 60, 80, 100, 130, 160, 200, 300, 500, 1000, 2000]) rows.push({ name: "gaps", signal: "SIGTERM", gap });
rows.forEach((row, i) => {
  row.dir = path.join(root, `row${i}`);
  fs.mkdirSync(row.dir);
  const out = fs.openSync(path.join(row.dir, "out"), "w");
  row.child = spawn("bash", [dispatch, "--worktree", wt, "--model", "qwen-plus", "do-it"], {
    detached: true, stdio: ["ignore", out, out],
    env: { ...process.env, STOP_ROW: row.dir, CODEX_EXEC_TIMEOUT: "60", CODEX_BIN: path.join(root, "codex"), CODEX_JOBS_DIR: path.join(row.dir, "jobs"),
      CODEX_REAP_HELPER: reap, HIMMEL_FLOW_RUNS_LEDGER: path.join(row.dir, "ledger"), ...(row.held ? { BASH_ENV: path.join(root, "hold.sh") } : {}) },
  });
  row.child.on("exit", (code, signal) => { row.rc = signal || code; });
});
(async () => {
  await until(() => rows.every(row => row.rc !== undefined || (read(path.join(row.dir, "pid")) && entries(path.join(row.dir, "jobs")))), 30000);
  await nap(100);
  for (const row of rows) {
    row.pid = Number(read(path.join(row.dir, "pid")));
    if (row.held) fs.writeFileSync(path.join(row.dir, "arm"), "");
    send(row, row.signal);
    if (row.gap === undefined) continue;
    const end = process.hrtime.bigint() + BigInt(row.gap * 1000);
    while (process.hrtime.bigint() < end);
    send(row, row.signal);
  }
  for (const row of rows.filter(row => row.held)) {
    row.reached = await until(() => fs.existsSync(path.join(row.dir, "held")), 15000);
    send(row, row.signal);
    fs.writeFileSync(path.join(row.dir, "sent"), "");
  }
  await until(() => rows.every(row => row.rc !== undefined), 30000);
  const groups = {};
  for (const row of rows) {
    const jobs = path.join(row.dir, "jobs"), bad = [];
    if (!row.pid) bad.push("codex never started");
    else if (alive(row.pid)) { bad.push("codex alive"); process.kill(row.pid, "SIGKILL"); }
    if (row.held && !row.reached) bad.push("never held");
    if (entries(jobs)) bad.push("live job entry");
    if (!entries(path.join(jobs, "failed"))) bad.push("no failed job entry");
    if (!read(path.join(row.dir, "ledger")).includes('"ev":"end"')) bad.push("no end row");
    if (row.rc !== CODE[row.signal]) bad.push(`exit ${row.rc}`);
    if (row.rc === undefined) try { process.kill(-row.child.pid, "SIGKILL"); } catch {}
    const group = groups[row.name] ||= { all: 0, bad: [] };
    group.all++;
    if (bad.length) group.bad.push((row.gap === undefined ? "" : `${row.gap} us: `) + bad.join(", "));
  }
  for (const [name, { all, bad }] of Object.entries(groups)) console.log(`${name}|${bad.length} of ${all}|${bad.join("; ")}`);
})();
EOF
T0="$(now_ms)"
node "$TMP/stops/run.js" "$TMP/stops" "$DISPATCH" "$WT" "$REAP_STUB" > "$TMP/stops/result" 2>&1 || true
echo "  (22 took $(( $(now_ms) - T0 )) ms)"
for row in 'one SIGTERM' 'one SIGINT' 'one SIGHUP' 'held SIGTERM' 'held SIGINT' 'held SIGHUP' gaps; do
  got="$(grep "^$row|" "$TMP/stops/result" || true)"
  case "$row" in
    one*) what="22a ${row#one } once: codex ends, the job entry closes, the exit code is kept" ;;
    held*) what="22b ${row#held } again before the clean-up has begun: codex ends, the job entry closes, the exit code is kept" ;;
    *) what="22c SIGTERM twice, 0 to 2 ms apart: codex ends and the job entry closes every time" ;;
  esac
  case "$got" in
    "$row|0 of "*) pass "$what" ;;
    *) fail "$what - lost ${got:-no result: $(cat "$TMP/stops/result")}" ;;
  esac
done

echo "--- 23: a stop signal as codex starts, and as the clean-up begins"
cat > "$TMP/stops/before.sh" <<'EOF'
trap 'if [[ "$BASH_COMMAND" == *STDIN_BRIEF*"-eq 0"* ]] && [ -n "${OUTPUT_PID:-}" ]; then
  : > "$STOP_ROW/held"
  n=0; while [ ! -e "$STOP_ROW/sent" ] && [ "$n" -lt 400 ]; do sleep 0.05; n=$((n + 1)); done
fi' DEBUG
EOF
cat > "$TMP/stops/reap.sh" <<'EOF'
: > "$STOP_ROW/held"
n=0; while [ ! -e "$STOP_ROW/sent" ] && [ "$n" -lt 400 ]; do sleep 0.05; n=$((n + 1)); done
: > "$STOP_ROW/reaped"
EOF
cat > "$TMP/stops/early.sh" <<'EOF'
trap 'if [ "$BASH_COMMAND" = "CODEX_CHILD_PID=\$!" ] && [ ! -e "$STOP_ROW/held" ]; then
  n=0; while [ ! -s "$STOP_ROW/pid" ] && [ "$n" -lt 200 ]; do sleep 0.05; n=$((n + 1)); done
  [ ! -s "$STOP_ROW/pid" ] || : > "$STOP_ROW/held"
  n=0; while [ ! -e "$STOP_ROW/sent" ] && [ "$n" -lt 400 ]; do sleep 0.05; n=$((n + 1)); done
fi' DEBUG
EOF
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\necho $$ > "$STOP_ROW/pid"\n' > "$TMP/stops/codex-ends"
: > "$TMP/stops/late.sh"
chmod +x "$TMP/stops/codex-ends"
cat "$TMP/stops/early.sh" - > "$TMP/stops/twice.sh" <<'EOF'
trap() {
  if [ -z "$1" ] && [ -e "$STOP_ROW/sent" ] && [ ! -e "$STOP_ROW/held2" ]; then
    : > "$STOP_ROW/held2"
    n=0; while [ ! -e "$STOP_ROW/sent2" ] && [ "$n" -lt 400 ]; do sleep 0.05; n=$((n + 1)); done
  fi
  builtin trap "$@"
}
EOF
cat > "$TMP/stops/window.js" <<'EOF'
const { spawn } = require("child_process");
const fs = require("fs"), path = require("path");
const [root, dispatch, wt, reap] = process.argv.slice(2);
const CODE = { SIGTERM: 143, SIGINT: 130, SIGHUP: 129 };
const nap = ms => new Promise(done => setTimeout(done, ms));
const until = async (check, ms) => { for (const end = Date.now() + ms; !check() && Date.now() < end;) await nap(10); return check(); };
const read = file => { try { return fs.readFileSync(file, "utf8"); } catch { return ""; } };
const alive = pid => { try { process.kill(pid, 0); return true; } catch { return false; } };
const entries = dir => { try { return fs.readdirSync(dir).filter(name => name.endsWith(".json")).length; } catch (e) { if (e.code === "ENOENT") return 0; throw e; } };
(async () => {
  for (const [moment, codex, hold] of [["before", "codex", "before.sh"], ["early", "codex", "early.sh"], ["late", "codex-ends", "late.sh"], ["group", "codex-ends", "late.sh"], ["twice", "codex", "twice.sh"]]) {
    const cleanup = moment === "late" || moment === "group";
    for (const signal of Object.keys(CODE)) {
      const dir = path.join(root, `${moment}-${signal}`), jobs = path.join(dir, "jobs"), bad = [];
      fs.mkdirSync(dir);
      const out = fs.openSync(path.join(dir, "out"), "w");
      const child = spawn("bash", [dispatch, "--worktree", wt, "--model", "qwen-plus", "do-it"], {
        detached: true, stdio: ["ignore", out, out],
        env: { ...process.env, STOP_ROW: dir, BASH_ENV: path.join(root, hold), CODEX_EXEC_TIMEOUT: "20", CODEX_BIN: path.join(root, codex),
          CODEX_JOBS_DIR: jobs, CODEX_REAP_HELPER: cleanup ? path.join(root, "reap.sh") : reap, HIMMEL_FLOW_RUNS_LEDGER: path.join(dir, "ledger") },
      });
      let rc;
      child.on("exit", (code, sig) => { rc = sig || code; });
      if (!await until(() => fs.existsSync(path.join(dir, "held")) || rc !== undefined, 15000) || rc !== undefined) bad.push("never held");
      try { process.kill(moment === "group" ? -child.pid : child.pid, signal); } catch { bad.push("signal not sent"); }
      fs.writeFileSync(path.join(dir, "sent"), "");
      if (moment === "twice") {
        if (!await until(() => fs.existsSync(path.join(dir, "held2")) || rc !== undefined, 15000) || rc !== undefined) bad.push("never held again");
        try { process.kill(child.pid, signal === "SIGINT" ? "SIGTERM" : "SIGINT"); } catch { bad.push("second signal not sent"); }
        fs.writeFileSync(path.join(dir, "sent2"), "");
      }
      if (!await until(() => rc !== undefined, 30000)) bad.push("launcher still running");
      const pid = Number(read(path.join(dir, "pid")));
      if (moment === "before" && pid) bad.push("codex started");
      if (moment !== "before" && (!Number.isSafeInteger(pid) || pid <= 1)) bad.push("no valid codex pid");
      if (cleanup && !fs.existsSync(path.join(dir, "reaped"))) bad.push("cleanup interrupted");
      if (pid > 1 && alive(pid)) { bad.push("codex alive"); process.kill(pid, "SIGKILL"); }
      try { process.kill(-child.pid, "SIGKILL"); } catch {}
      if (entries(jobs)) bad.push("live job entry");
      if (moment === "twice" && !entries(path.join(jobs, "failed"))) bad.push("no failed job entry");
      const end = read(path.join(dir, "ledger")).trim().split("\n").filter(Boolean).map(JSON.parse).filter(row => row.ev === "end");
      if (end.length !== 1 || end[0].exit_code !== CODE[signal] || end[0].outcome !== "error") bad.push("wrong end row");
      if (rc !== CODE[signal]) bad.push(`exit ${rc}`);
      if (bad.length) bad.push(`end rows: ${JSON.stringify(end)}`);
      console.log(`${moment} ${signal}|${bad.join(", ") || "ok"}`);
    }
  }
  process.exit(0);
})();
EOF
node "$TMP/stops/window.js" "$TMP/stops" "$DISPATCH" "$WT" "$REAP_STUB" > "$TMP/stops/window" 2>&1 || true
for stop in SIGTERM SIGINT SIGHUP; do
  if grep -qx "before $stop|ok" "$TMP/stops/window"; then pass "23d $stop before launch: codex never starts"; else fail "23d $stop: $(cat "$TMP/stops/window")"; fi
  if grep -qx "early $stop|ok" "$TMP/stops/window"; then pass "23a $stop before the process number is noted: codex ends, the job entry closes, the exit code is kept"; else fail "23a $stop: $(cat "$TMP/stops/window")"; fi
  if grep -qx "late $stop|ok" "$TMP/stops/window"; then pass "23b $stop as the clean-up begins: the job entry closes, the exit code is kept"; else fail "23b $stop: $(cat "$TMP/stops/window")"; fi
  if grep -qx "group $stop|ok" "$TMP/stops/window"; then pass "23e $stop to the whole group lets cleanup finish"; else fail "23e $stop: $(cat "$TMP/stops/window")"; fi
  if grep -qx "twice $stop|ok" "$TMP/stops/window"; then pass "23c $stop again as the clean-up of a deferred stop begins: codex ends, the job entry is kept as failed"; else fail "23c $stop: $(cat "$TMP/stops/window")"; fi
done

echo
if [ "$fails" -ne 0 ]; then
  echo "FAILED: $fails test(s)"; exit 1
fi
echo "ALL PASS"
