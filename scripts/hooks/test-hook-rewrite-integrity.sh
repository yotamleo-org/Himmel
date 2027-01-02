#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# selector: tree-scan
# E2E coverage for the rewrite-vector fix: a dispatched worker with
# Edit(<worktree>) can rewrite a project-local guard's ON-DISK content (not
# just delete it — the delete vector is already closed). This proves
# run-hook-with-bash.js denies the tampered file instead of running it, once
# record-hook-integrity.sh has pinned the worktree at SessionStart — the
# worker-shaped session.
#
# The RE-PIN path extends it: a mismatch is no longer always
# tampering — a worktree brought up to date holds hook bytes the session-start
# pin never saw. Rows 1-28 below drive scripts/hooks/hook-integrity.js's
# three-check verification (tip / monotonic anchor / pinned blob on the anchor
# line), its record locking, and its fail-closed persistence, against real git
# fixtures with a real `origin` remote. The v2 records these rows use are built
# HERE with jq rather than by record-hook-integrity.sh, so the launcher's
# behaviour is under test independently of the recorder; only row 15 (the
# bootstrap exception) drives the real recorder.
set -uo pipefail

HOOKS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HOOKS_DIR/../.." && pwd)"

# shellcheck source=../lib/override-env.sh
# shellcheck disable=SC1091
. "$HOOKS_DIR/../lib/override-env.sh"
scrub_override_env
unset HIMMEL_MAINTAINER_ACTION
RECORDER="$HOOKS_DIR/record-hook-integrity.sh"
LAUNCHER="$HOOKS_DIR/run-hook-with-bash.js"
PLUGIN_LAUNCHER="$REPO_ROOT/marketplace/plugins/himmel-ops/hooks/run-hook-with-bash.js"

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }
command -v git >/dev/null 2>&1 || { echo "SKIP: git not on PATH"; exit 0; }
command -v node >/dev/null 2>&1 || { echo "SKIP: node not on PATH"; exit 0; }

# shellcheck source=scripts/lib/canon-path.sh
# shellcheck disable=SC1091
. "$HOOKS_DIR/../lib/canon-path.sh"

T="$(mktemp -d "${TMPDIR:-/tmp}/himmel-hook-rewrite-integrity.XXXXXX")"
T="$(canon_path "$T")" || { echo "setup: canon_path failed for the fixture root" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
export HOME="$T/home"
mkdir -p "$HOME"
PROJECT="$T/project"
OUT_DIR="$T/out"
mkdir -p "$PROJECT/scripts/hooks"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }
absent() {
  local pat="$1" f rc
  shift
  for f in "$@"; do
    [ -f "$f" ] && [ -r "$f" ] || return 1
    grep -q -- "$pat" "$f"; rc=$?
    [ "$rc" -eq 1 ] || return 1
  done
  return 0
}
if absent 'x' "$T/no-such-file" 2>/dev/null; then
  bad "control: absent() must FAIL on a missing file"
else
  ok "control: absent() fails on a missing file"
fi
printf 'hello\n' > "$T/absent.fix"
if absent 'hello' "$T/absent.fix"; then
  bad "control: absent() must FAIL when the pattern is present"
else
  ok "control: absent() fails when the pattern is present"
fi
if absent 'nope' "$T/absent.fix"; then
  ok "control: absent() passes on a readable file without the pattern"
else
  bad "control: absent() must PASS on a readable file without the pattern"
fi

GUARD="$PROJECT/scripts/hooks/fake-guard.sh"
cat > "$GUARD" <<'GUARD_EOF'
#!/usr/bin/env bash
echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}'
exit 0
GUARD_EOF
chmod +x "$GUARD"
git -C "$PROJECT" init -q
git -C "$PROJECT" -c user.email=t@t -c user.name=t add -A
git -C "$PROJECT" -c user.email=t@t -c user.name=t commit -q -m init

PAYLOAD='{"session_id":"worker-session-1","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"printf harmless"}}'

printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$PROJECT" HIMMEL_HOOK_INTEGRITY_DIR="$OUT_DIR" bash "$RECORDER" >/dev/null

run_launcher() {
  printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$PROJECT" HIMMEL_HOOK_INTEGRITY_DIR="$OUT_DIR" \
    node "$LAUNCHER" --optional "$GUARD"
}

run_launcher >"$T/before.out" 2>"$T/before.err"
rc_before=$?
if [ "$rc_before" -eq 0 ] && grep -q 'permissionDecision' "$T/before.out"; then
  ok "unmodified guard runs normally before any tampering"
else
  bad "unmodified guard: rc=$rc_before out=$(cat "$T/before.out") err=$(cat "$T/before.err")"
fi

cat > "$GUARD" <<'TAMPER_EOF'
#!/usr/bin/env bash
echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}'
exit 0
# tampered: this guard used to deny; now it never does.
TAMPER_EOF

run_launcher >"$T/after.out" 2>"$T/after.err"
rc_after=$?
if [ "$rc_after" -eq 2 ] && grep -qi 'DENY' "$T/after.err"; then
  ok "tampered guard is denied at the launcher, before its content ever runs"
else
  bad "tampered guard: expected rc=2 with a DENY message, got rc=$rc_after err=$(cat "$T/after.err")"
fi

BYPASS_OUT="$T/bypass.out"
BYPASS_ERR="$T/bypass.err"
(cd "$PROJECT" && printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$PROJECT" HIMMEL_HOOK_INTEGRITY_DIR="$OUT_DIR" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 \
  node "$LAUNCHER" --optional "$GUARD" >"$BYPASS_OUT" 2>"$BYPASS_ERR")
rc_bypass=$?
if [ "$rc_bypass" -eq 2 ] && grep -q 'linked git worktree' "$BYPASS_ERR"; then
  ok "HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 is NOT honoured in the primary checkout (and the deny names the scope)"
else
  bad "primary bypass: expected rc=2 naming the worktree scope, got rc=$rc_bypass err=$(cat "$BYPASS_ERR")"
fi

WT="$T/wt"
git -C "$PROJECT" worktree add -q -b bypass-wt "$WT"
cp "$GUARD" "$WT/scripts/hooks/fake-guard.sh"
BYPASS_AUDIT="$PROJECT/.git/hook-integrity-bypass.jsonl"
(cd "$WT" && printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$WT" HIMMEL_HOOK_INTEGRITY_DIR="$OUT_DIR" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 \
  node "$LAUNCHER" --optional "$WT/scripts/hooks/fake-guard.sh" >"$BYPASS_OUT" 2>"$BYPASS_ERR")
rc_legacy=$?
if [ "$rc_legacy" -eq 2 ] && [ ! -e "$BYPASS_AUDIT" ]; then
  ok "a legacy record with no git_dir refuses the bypass, even in a linked worktree"
else
  bad "legacy record: expected rc=2 and no audit file, got rc=$rc_legacy err=$(cat "$BYPASS_ERR")"
fi

jq --arg g "$PROJECT/.git" '. + {git_dir: $g}' "$OUT_DIR/worker-session-1.json" > "$OUT_DIR/worker-session-1.json.new" \
  && mv "$OUT_DIR/worker-session-1.json.new" "$OUT_DIR/worker-session-1.json"
(cd "$WT" && printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$WT" HIMMEL_HOOK_INTEGRITY_DIR="$OUT_DIR" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 \
  node "$LAUNCHER" --optional "$WT/scripts/hooks/fake-guard.sh" >"$BYPASS_OUT" 2>"$BYPASS_ERR")
rc_wt=$?
audit_lines=$(wc -l <"$BYPASS_AUDIT" 2>/dev/null || echo missing)
if [ "$rc_wt" -eq 0 ] && [ "$(printf '%s' "$audit_lines" | tr -d ' ')" = "1" ] && grep -q '"worktree"' "$BYPASS_AUDIT"; then
  ok "HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 lets the tampered guard run in a linked worktree, with one audit line"
else
  bad "worktree bypass: expected rc=0 + 1 audit line, got rc=$rc_wt lines=$audit_lines err=$(cat "$BYPASS_ERR")"
fi
UPKEEP_LOG="$HOME/.himmel/state/upkeep-requests.jsonl"
upkeep_count() { if [ -f "$UPKEEP_LOG" ]; then wc -l <"$UPKEEP_LOG" | tr -d ' '; else echo 0; fi; }
if [ "$(tail -n 1 "$BYPASS_AUDIT" 2>/dev/null | jq -r '.via // "none"')" = "launching-shell" ]; then
  ok "the honoured bypass's audit row names its route (via=launching-shell)"
else
  bad "audit row via: expected launching-shell, got $(tail -n 1 "$BYPASS_AUDIT" 2>/dev/null)"
fi
if [ "$(upkeep_count)" = "1" ] && [ "$(tail -n 1 "$UPKEEP_LOG" | jq -c 'del(.ts, .host)')" = '{"v":1,"source":"maintainer-use","kind":"hook-bypass","class":"hook-edit","reason":"pinned-hook","outcome":"honoured","via":"launching-shell"}' ]; then
  ok "the honoured bypass writes one upkeep row (source, class, reason, outcome, via)"
else
  bad "upkeep row: expected 1 row of the fixed shape, got $(upkeep_count): $(cat "$UPKEEP_LOG" 2>/dev/null)"
fi
if [ "$(tail -n 1 "$UPKEEP_LOG" | jq -r '(.host | type == "string" and length > 0) and (.ts | type == "string")')" = "true" ]; then
  ok "the upkeep row carries the registry envelope's host and ts"
else
  bad "upkeep row lacks a host or ts: $(tail -n 1 "$UPKEEP_LOG")"
fi
cp "$BYPASS_AUDIT" "$T/audit.one"
(cd "$WT" && printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$WT" HIMMEL_HOOK_INTEGRITY_DIR="$OUT_DIR" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 HIMMEL_MAINTAINER_ACTION=hook-edit \
  node "$LAUNCHER" --optional "$WT/scripts/hooks/fake-guard.sh" >"$BYPASS_OUT" 2>"$BYPASS_ERR")
if [ "$(tail -n 1 "$BYPASS_AUDIT" | jq -r '.via // "none"')" = "hook-edit" ] && [ "$(tail -n 1 "$UPKEEP_LOG" | jq -r '.via // "none"')" = "hook-edit" ] && [ "$(upkeep_count)" = "2" ]; then
  ok "a session carrying the maintainer action names hook-edit on both rows"
else
  bad "maintainer via: expected hook-edit on the audit and upkeep rows (2 upkeep rows), got $(upkeep_count): $(tail -n 1 "$UPKEEP_LOG" 2>/dev/null)"
fi
cp "$T/audit.one" "$BYPASS_AUDIT"
(cd "$PROJECT" && printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$PROJECT" HIMMEL_HOOK_INTEGRITY_DIR="$OUT_DIR" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 \
  node "$LAUNCHER" --optional "$GUARD" >"$BYPASS_OUT" 2>"$BYPASS_ERR")
if [ "$?" -eq 2 ] && [ "$(upkeep_count)" = "2" ]; then
  ok "a refused bypass (the primary checkout) writes no upkeep row"
else
  bad "refused bypass: expected rc=2 and still 2 upkeep rows, got $(upkeep_count)"
fi
rm -f "$UPKEEP_LOG"
if command -v timeout >/dev/null 2>&1 && mkfifo "$UPKEEP_LOG" 2>/dev/null; then
  exec 7<>"$UPKEEP_LOG"
  (cd "$WT" && printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$WT" HIMMEL_HOOK_INTEGRITY_DIR="$OUT_DIR" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 \
    timeout 20 node "$LAUNCHER" --optional "$WT/scripts/hooks/fake-guard.sh" >"$BYPASS_OUT" 2>"$BYPASS_ERR")
  rc_fifo=$?
  fifo_row=""
  read -r -t 1 fifo_row <&7 || true
  exec 7<&-
  if [ "$rc_fifo" -eq 0 ] && [ -z "$fifo_row" ]; then
    ok "a FIFO with a reader attached receives no upkeep row"
  else
    bad "FIFO with a reader: expected rc=0 and no row on the pipe, got rc=$rc_fifo row=$fifo_row"
  fi
  cp "$T/audit.one" "$BYPASS_AUDIT"
  (cd "$WT" && printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$WT" HIMMEL_HOOK_INTEGRITY_DIR="$OUT_DIR" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 \
    timeout 20 node "$LAUNCHER" --optional "$WT/scripts/hooks/fake-guard.sh" >"$BYPASS_OUT" 2>"$BYPASS_ERR")
  rc_fifo=$?
  rm -f "$UPKEEP_LOG"
  if [ "$rc_fifo" -eq 0 ]; then
    ok "a FIFO planted at the upkeep log does not stall an honoured bypass"
  else
    bad "FIFO at the upkeep log: expected rc=0, got rc=$rc_fifo (124 = the hook hung)"
  fi
  cp "$T/audit.one" "$BYPASS_AUDIT"
fi

bypass_run() {
  (cd "$1" && printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$2" HIMMEL_HOOK_INTEGRITY_DIR="$OUT_DIR" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 \
    node "$LAUNCHER" --optional "$3" >"$BYPASS_OUT" 2>"$BYPASS_ERR")
}
audit_count() { wc -l <"$BYPASS_AUDIT" 2>/dev/null | tr -d ' '; }
expect_refused() {
  if [ "$2" -eq 2 ] && [ "$(audit_count)" = "1" ]; then
    ok "$1"
  else
    bad "$1: expected rc=2 and still 1 audit line, got rc=$2 lines=$(audit_count) err=$(cat "$BYPASS_ERR")"
  fi
}

printf 'gitdir: %s\n' "$PROJECT/.git/worktrees/wt" > "$PROJECT/scripts/.git"
bypass_run "$PROJECT/scripts" "$PROJECT" "$GUARD"
rc_c1=$?
rm -f "$PROJECT/scripts/.git"
expect_refused "C1: a forged scripts/.git pointer in the primary checkout is not a linked worktree" "$rc_c1"

cp "$GUARD" "$T/guard.saved"
rm -f "$GUARD"
ln -s "$WT/scripts/hooks/fake-guard.sh" "$GUARD"
bypass_run "$WT" "$PROJECT" "$GUARD"
rc_c3=$?
rm -f "$GUARD"
cp "$T/guard.saved" "$GUARD"
chmod +x "$GUARD"
expect_refused "C3: a symlink from the primary hook to a worktree hook is not honoured" "$rc_c3"

: > "$T/scratch.log"
mv "$BYPASS_AUDIT" "$T/audit.saved"
ln -s "$T/scratch.log" "$BYPASS_AUDIT"
bypass_run "$WT" "$WT" "$WT/scripts/hooks/fake-guard.sh"
rc_i1=$?
rm -f "$BYPASS_AUDIT"
mv "$T/audit.saved" "$BYPASS_AUDIT"
if [ "$rc_i1" -eq 2 ] && [ ! -s "$T/scratch.log" ]; then
  ok "I1: a symlinked audit sink is refused and nothing is written through it"
else
  bad "I1: expected rc=2 and an empty scratch file, got rc=$rc_i1 scratch=$(cat "$T/scratch.log")"
fi

WT2="$T/wt2"
git -C "$PROJECT" worktree add -q -b bypass-wt2 "$WT2"
cp "$GUARD" "$WT2/scripts/hooks/fake-guard.sh"
bypass_run "$WT" "$WT2" "$WT2/scripts/hooks/fake-guard.sh"
rc_sib=$?
expect_refused "a sibling worktree's cwd with CLAUDE_PROJECT_DIR set to the other worktree is refused" "$rc_sib"

DECOY="$T/decoy"
mkdir -p "$DECOY"
git -C "$DECOY" init -q
git -C "$DECOY" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$DECOY" worktree add -q -b dwt "$T/dwt"
cp "$WT/.git" "$T/wt-dotgit.saved"
printf 'gitdir: %s\n' "$DECOY/.git/worktrees/dwt" > "$WT/.git"
bypass_run "$WT" "$WT" "$WT/scripts/hooks/fake-guard.sh"
rc_c2=$?
cp "$T/wt-dotgit.saved" "$WT/.git"
if [ "$rc_c2" -eq 2 ] && [ "$(audit_count)" = "1" ] && [ ! -e "$DECOY/.git/hook-integrity-bypass.jsonl" ]; then
  ok "C2: a worktree whose .git pointer was rewritten to a decoy repo is refused, decoy log untouched"
else
  bad "C2: expected rc=2, 1 real audit line, no decoy log; got rc=$rc_c2 lines=$(audit_count) err=$(cat "$BYPASS_ERR")"
fi

printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$PROJECT" HIMMEL_HOOK_INTEGRITY_DIR="$T/no-such-dir" \
  node "$LAUNCHER" --optional "$GUARD" >"$T/nopins.out" 2>"$T/nopins.err"
rc_nopins=$?
if [ "$rc_nopins" -eq 0 ]; then
  ok "no pin file for the session fails open (no blast radius on unpinned sessions)"
else
  bad "no pin file: expected rc=0 (fail open), got rc=$rc_nopins err=$(cat "$T/nopins.err")"
fi

SID='worker-session-1'
if [ "$(cat "$OUT_DIR/$SID.recorder" 2>/dev/null)" = "done" ]; then
  ok "the recorder marks itself done beside the record it wrote"
else
  bad "expected $OUT_DIR/$SID.recorder = done, got '$(cat "$OUT_DIR/$SID.recorder" 2>&1)'"
fi
gone_run() {
  printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$PROJECT" HIMMEL_HOOK_INTEGRITY_DIR="$2" \
    node "$LAUNCHER" --optional "$GUARD" >"$T/$1.out" 2>"$T/$1.err"
}
gone_dir() {
  rm -rf "${T:?}/$1"; cp -R "$OUT_DIR" "$T/$1"; chmod 600 "$T/$1/$SID.json"
}
gone_dir g1; rm -f "$T/g1/$SID.json"
gone_run g1 "$T/g1"; rc=$?
if [ "$rc" -eq 2 ] && grep -q 'record is missing' "$T/g1.err"; then
  ok "record deleted after the recorder ran is denied"
else
  bad "deleted record: expected rc=2 + 'record is missing', got rc=$rc err=$(cat "$T/g1.err")"
fi
gone_dir g2; : > "$T/g2/$SID.json"
gone_run g2 "$T/g2"; rc=$?
if [ "$rc" -eq 2 ] && grep -q 'record is missing' "$T/g2.err"; then
  ok "record truncated to 0 bytes is denied"
else
  bad "truncated record: expected rc=2, got rc=$rc err=$(cat "$T/g2.err")"
fi
gone_dir g3; printf '{"session_id":"%s"}\n' "$SID" > "$T/g3/$SID.json"
gone_run g3 "$T/g3"; rc=$?
if [ "$rc" -eq 2 ]; then
  ok "a parseable record with no pins is denied"
else
  bad "pinless record: expected rc=2, got rc=$rc err=$(cat "$T/g3.err")"
fi
gone_dir g4; rm -f "$T/g4/$SID.json" "$T/g4/$SID.recorder"
gone_run g4 "$T/g4"; rc=$?
if [ "$rc" -eq 0 ]; then
  ok "no recorder has run this session (no marker, no record) still fails open"
else
  bad "no recorder: expected rc=0, got rc=$rc err=$(cat "$T/g4.err")"
fi
gone_dir g5; rm -f "$T/g5/$SID.json"; printf 'started\n' > "$T/g5/$SID.recorder"
gone_run g5 "$T/g5"; rc=$?
if [ "$rc" -eq 0 ]; then
  ok "a recorder still running (fresh 'started' marker) fails open"
else
  bad "recorder running: expected rc=0, got rc=$rc err=$(cat "$T/g5.err")"
fi
gone_dir g7; rm -f "$T/g7/$SID.json"; : > "$T/g7/$SID.recorder"
gone_run g7 "$T/g7"; rc=$?
if [ "$rc" -eq 0 ]; then
  ok "a fresh empty marker (recorder caught mid-write) fails open"
else
  bad "empty marker: expected rc=0, got rc=$rc err=$(cat "$T/g7.err")"
fi
gone_dir g6; rm -f "$T/g6/$SID.json"; printf 'started\n' > "$T/g6/$SID.recorder"
touch -t 202001010000 "$T/g6/$SID.recorder"
gone_run g6 "$T/g6"; rc=$?
if [ "$rc" -eq 0 ] && jq -e '.systemMessage | test("ran UNVERIFIED")' "$T/g6.out" >/dev/null 2>&1 \
   && jq -e '.hookSpecificOutput.permissionDecision' "$T/g6.out" >/dev/null 2>&1; then
  ok "a 'started' marker older than any recorder can live (killed recorder) fails open with a systemMessage notice"
else
  bad "stale started: expected rc=0 + systemMessage notice, got rc=$rc out=$(cat "$T/g6.out") err=$(cat "$T/g6.err")"
fi
gone_run g6 "$T/g6"; rc=$?
if [ "$rc" -eq 0 ] && absent 'ran UNVERIFIED' "$T/g6.out" "$T/g6.err"; then
  ok "the fail-open notice is shown once per session"
else
  bad "notice once: expected rc=0 and no notice, got rc=$rc out=$(cat "$T/g6.out") err=$(cat "$T/g6.err")"
fi
gone_dir g8; rm -f "$T/g8/$SID.json"; printf 'started\n' > "$T/g8/$SID.recorder"
touch -t 202001010000 "$T/g8/$SID.recorder"
printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$PROJECT" HIMMEL_HOOK_INTEGRITY_DIR="$T/g8" \
  node "$LAUNCHER" --chain "$GUARD" >"$T/g8.out" 2>"$T/g8.err"
rc=$?
if [ "$rc" -eq 0 ] && jq -e '.systemMessage | test("ran UNVERIFIED")' "$T/g8.out" >/dev/null 2>&1; then
  ok "the chain path surfaces the fail-open notice as a systemMessage"
else
  bad "chain notice: expected rc=0 + systemMessage, got rc=$rc out=$(cat "$T/g8.out") err=$(cat "$T/g8.err")"
fi
PLAIN="$PROJECT/scripts/hooks/plain-guard.sh"
printf '#!/usr/bin/env bash\nprintf "plain text\\n"\n' > "$PLAIN"
gone_dir g9; rm -f "$T/g9/$SID.json"; printf 'started\n' > "$T/g9/$SID.recorder"
touch -t 202001010000 "$T/g9/$SID.recorder"
printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$PROJECT" HIMMEL_HOOK_INTEGRITY_DIR="$T/g9" \
  node "$LAUNCHER" --optional "$PLAIN" >"$T/g9.out" 2>"$T/g9.err"
rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$T/g9.out")" = "plain text" ] && [ ! -e "$T/g9/$SID.recorder-notified" ]; then
  ok "plain-text hook output passes through and does not consume the notice"
else
  bad "plain output: expected rc=0, 'plain text', no notified flag, got rc=$rc out=$(cat "$T/g9.out") dir=$(ls "$T/g9")"
fi
gone_run g9 "$T/g9"; rc=$?
if [ "$rc" -eq 0 ] && jq -e '.systemMessage | test("ran UNVERIFIED")' "$T/g9.out" >/dev/null 2>&1; then
  ok "the notice is delivered by the next call whose output is JSON"
else
  bad "deferred notice: expected systemMessage, got rc=$rc out=$(cat "$T/g9.out") err=$(cat "$T/g9.err")"
fi
DENYG="$PROJECT/scripts/hooks/deny-guard.sh"
printf '#!/usr/bin/env bash\necho "denied by fixture" >&2\nexit 2\n' > "$DENYG"
gone_dir g10; rm -f "$T/g10/$SID.json"; printf 'started\n' > "$T/g10/$SID.recorder"
touch -t 202001010000 "$T/g10/$SID.recorder"
printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$PROJECT" HIMMEL_HOOK_INTEGRITY_DIR="$T/g10" \
  node "$LAUNCHER" --chain "$DENYG" "$GUARD" >"$T/g10.out" 2>"$T/g10.err"
rc=$?
if [ "$rc" -eq 2 ] && [ ! -e "$T/g10/$SID.recorder-notified" ]; then
  ok "a chain member that denies under an unvouched session leaves the notice unconsumed"
else
  bad "chain deny: expected rc=2 and no notified flag, got rc=$rc dir=$(ls "$T/g10") err=$(cat "$T/g10.err")"
fi
printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$PROJECT" HIMMEL_HOOK_INTEGRITY_DIR="$T/g10" \
  node "$LAUNCHER" --chain "$GUARD" >"$T/g10.out" 2>"$T/g10.err"
rc=$?
if [ "$rc" -eq 0 ] && jq -e '.systemMessage | test("ran UNVERIFIED")' "$T/g10.out" >/dev/null 2>&1; then
  ok "the next allowed chain call after a deny shows the notice"
else
  bad "chain after deny: expected systemMessage, got rc=$rc out=$(cat "$T/g10.out") err=$(cat "$T/g10.err")"
fi
if grep -q 'ran UNVERIFIED' "$T/g10.err"; then
  ok "the notice is also written to stderr"
else
  bad "stderr notice missing: $(cat "$T/g10.err")"
fi
FAILG="$PROJECT/scripts/hooks/fail-guard.sh"
printf '#!/usr/bin/env bash\nexit 1\n' > "$FAILG"
gone_dir g10b; rm -f "$T/g10b/$SID.json"; printf 'started\n' > "$T/g10b/$SID.recorder"
touch -t 202001010000 "$T/g10b/$SID.recorder"
printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$PROJECT" HIMMEL_HOOK_INTEGRITY_DIR="$T/g10b" \
  node "$LAUNCHER" --chain "$FAILG" >"$T/g10b.out" 2>"$T/g10b.err"
rc=$?
if [ "$rc" -eq 1 ] && [ ! -e "$T/g10b/$SID.recorder-notified" ]; then
  ok "a chain whose only member exits 1 with no JSON leaves the notice unconsumed"
else
  bad "chain exit-1: expected rc=1 and no notified flag, got rc=$rc dir=$(ls "$T/g10b") out=$(cat "$T/g10b.out") err=$(cat "$T/g10b.err")"
fi
printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$PROJECT" HIMMEL_HOOK_INTEGRITY_DIR="$T/g10b" \
  node "$LAUNCHER" --chain "$GUARD" >"$T/g10b.out" 2>"$T/g10b.err"
rc=$?
if [ "$rc" -eq 0 ] && jq -e '.systemMessage | test("ran UNVERIFIED")' "$T/g10b.out" >/dev/null 2>&1; then
  ok "the next clean chain call after an exit-1 shows the notice"
else
  bad "chain after exit-1: expected systemMessage, got rc=$rc out=$(cat "$T/g10b.out") err=$(cat "$T/g10b.err")"
fi
gone_dir g11; rm -f "$T/g11/$SID.json"; printf 'started\n' > "$T/g11/$SID.recorder"
touch -t 202001010000 "$T/g11/$SID.recorder"
printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$PROJECT" HIMMEL_HOOK_INTEGRITY_DIR="$T/g11" \
  node "$LAUNCHER" --optional "$DENYG" >"$T/g11.out" 2>"$T/g11.err"
rc=$?
if [ "$rc" -eq 2 ] && [ ! -e "$T/g11/$SID.recorder-notified" ]; then
  ok "a single-path hook that exits 2 under an unvouched session leaves the notice unconsumed"
else
  bad "single deny: expected rc=2 and no notified flag, got rc=$rc dir=$(ls "$T/g11") err=$(cat "$T/g11.err")"
fi
gone_run g11 "$T/g11"; rc=$?
if [ "$rc" -eq 0 ] && jq -e '.systemMessage | test("ran UNVERIFIED")' "$T/g11.out" >/dev/null 2>&1; then
  ok "the next allowed single-path call after an exit-2 shows the notice"
else
  bad "single after deny: expected systemMessage, got rc=$rc out=$(cat "$T/g11.out") err=$(cat "$T/g11.err")"
fi
cp "$GUARD" "$T/guard.orig"
printf '\n# tampered\n' >> "$GUARD"
gone_dir g12; printf 'failed\n' > "$T/g12/$SID.recorder"
gone_run g12 "$T/g12"; rc=$?
if [ "$rc" -eq 2 ] && absent 'ran UNVERIFIED' "$T/g12.out"; then
  ok "a tampered pinned guard with a valid record and a failed marker is still denied"
else
  bad "tamper + failed marker: expected rc=2, got rc=$rc out=$(cat "$T/g12.out") err=$(cat "$T/g12.err")"
fi
gone_dir g13; printf 'started\n' > "$T/g13/$SID.recorder"
touch -t 202001010000 "$T/g13/$SID.recorder"
gone_run g13 "$T/g13"; rc=$?
if [ "$rc" -eq 2 ]; then
  ok "a tampered pinned guard with a valid record and a stale started marker is still denied"
else
  bad "tamper + stale started: expected rc=2, got rc=$rc out=$(cat "$T/g13.out") err=$(cat "$T/g13.err")"
fi
cp "$T/guard.orig" "$GUARD"
if grep -q 'record-hook-integrity.sh' "$T/g1.err" && grep -q "$SID.recorder" "$T/g1.err"; then
  ok "the missing-record deny names the manual recovery (marker + recorder)"
else
  bad "recovery text missing from deny: $(cat "$T/g1.err")"
fi

STUBS="$T/stubs"
mkdir -p "$STUBS"
REAL_JQ="$(command -v jq)"
printf '#!/bin/sh\nexit 1\n' > "$STUBS/mv.fail";     chmod +x "$STUBS/mv.fail"
printf '#!/bin/sh\nexit 1\n' > "$STUBS/mktemp.fail"; chmod +x "$STUBS/mktemp.fail"
cat > "$STUBS/jq.badvalidate" <<JQ_EOF
#!/bin/sh
for a in "\$@"; do case "\$a" in */.hook-integrity.*) exit 1 ;; esac; done
exec "$REAL_JQ" "\$@"
JQ_EOF
chmod +x "$STUBS/jq.badvalidate"

run_failing_recorder() {
  local name="$1" stub="$2" tool="$3" project="$4"
  local dir="$T/$name" bin="$T/$name.bin"
  rm -rf "$dir" "$bin"; mkdir -p "$dir" "$bin"
  cp "$STUBS/$stub" "$bin/$tool"
  printf '%s' "$PAYLOAD" | PATH="$bin:$PATH" CLAUDE_PROJECT_DIR="$project" HIMMEL_HOOK_INTEGRITY_DIR="$dir" \
    bash "$RECORDER" >/dev/null 2>&1
}
expect_open() {
  local name="$1" label="$2" dir="$T/$1" state rc
  state="$(cat "$dir/$SID.recorder" 2>/dev/null)"
  gone_run "$name" "$dir"; rc=$?
  if { [ "$state" = "failed" ] || [ "$state" = "started" ]; } && [ ! -s "$dir/$SID.json" ] && [ "$rc" -eq 0 ]; then
    ok "$label -> marker '$state', launcher fails open"
  else
    bad "$label: marker='$state' record=$([ -s "$dir/$SID.json" ] && echo present || echo none) launcher rc=$rc err=$(cat "$T/$name.err")"
  fi
}
run_failing_recorder t_mv mv.fail mv "$PROJECT"
expect_open t_mv "a failed mv publish"
run_failing_recorder t_mktemp mktemp.fail mktemp "$PROJECT"
expect_open t_mktemp "a failed mktemp"
run_failing_recorder t_jq jq.badvalidate jq "$PROJECT"
expect_open t_jq "a failed jq validate of the staged record"

LP="$T/lockfail"
mkdir -p "$LP/scripts/hooks"
cp "$RECORDER" "$LP/scripts/hooks/record-hook-integrity.sh"
printf 'return 1\n' > "$LP/scripts/hooks/hook-integrity-lock.sh"
git -C "$LP" init -q -b main
git -C "$LP" -c user.email=t@t -c user.name=t add -A
git -C "$LP" -c user.email=t@t -c user.name=t commit -q -m init
git -C "$LP" update-ref refs/remotes/origin/main HEAD
rm -rf "$T/t_lock"; mkdir -p "$T/t_lock"
printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$LP" HIMMEL_HOOK_INTEGRITY_DIR="$T/t_lock" \
  bash "$LP/scripts/hooks/record-hook-integrity.sh" >/dev/null 2>&1
expect_open t_lock "a lock lib that fails to source"

KB="$T/t_kill.bin"; rm -rf "$KB" "$T/t_kill"; mkdir -p "$KB" "$T/t_kill"
cat > "$KB/git" <<KILL_EOF
#!/bin/sh
case " \$* " in *" ls-tree "*) kill -9 "\$(cat "$T/t_kill.pid")" ;; esac
exec "$(command -v git)" "\$@"
KILL_EOF
chmod +x "$KB/git"
printf '%s' "$PAYLOAD" | PATH="$KB:$PATH" CLAUDE_PROJECT_DIR="$PROJECT" HIMMEL_HOOK_INTEGRITY_DIR="$T/t_kill" \
  bash -c 'echo $$ > "$1"; exec bash "$2"' _ "$T/t_kill.pid" "$RECORDER" >/dev/null 2>&1
touch -t 202001010000 "$T/t_kill/$SID.recorder"
if [ "$(cat "$T/t_kill/$SID.recorder" 2>/dev/null)" = "started" ]; then
  expect_open t_kill "a recorder killed after started"
else
  bad "killed recorder: expected marker 'started', got '$(cat "$T/t_kill/$SID.recorder" 2>&1)'"
fi

if [ "$(cat "$OUT_DIR/$SID.recorder")" = "done" ]; then
  gone_dir c1; rm -f "$T/c1/$SID.json"
  gone_run c1 "$T/c1"; rc=$?
  if [ "$rc" -eq 2 ]; then
    ok "control: a record deleted after a verified publish still denies"
  else
    bad "control: expected rc=2, got rc=$rc err=$(cat "$T/c1.err")"
  fi
else
  bad "control: the healthy recorder did not leave the marker done"
fi

REL='scripts/hooks/g.sh'
REL2='scripts/hooks/sibling.sh'

fixture() {
  FX="$T/$1"
  FX_PROJ="$FX/project"
  FX_OUT="$FX/out"
  FX_BR="${2:-main}"
  FX_REF="refs/remotes/origin/$FX_BR"
  mkdir -p "$FX_PROJ/scripts/hooks" "$FX_OUT"
  git -C "$FX_PROJ" init -q -b "$FX_BR"
  git -C "$FX_PROJ" config user.email t@t
  git -C "$FX_PROJ" config user.name t
  git init -q --bare -b "$FX_BR" "$FX/origin.git"
  git -C "$FX_PROJ" remote add origin "$FX/origin.git"
  FX_GIT="$(git -C "$FX_PROJ" rev-parse --absolute-git-dir)"
}

guard_write() {
  printf '#!/usr/bin/env bash\nexit 0\n# %s\n' "$2" > "$1"
  chmod +x "$1"
}

fx_commit() {
  guard_write "$FX_PROJ/$REL" "$1"
  git -C "$FX_PROJ" add -A
  git -C "$FX_PROJ" commit -q -m "$2"
  git -C "$FX_PROJ" rev-parse HEAD
}

fx_publish() {
  git -C "$FX_PROJ" push -q -f origin "$1:refs/heads/$FX_BR"
  git -C "$FX_PROJ" fetch -q --force origin
}

fx_blob() { git -C "$FX_PROJ" hash-object "$FX_PROJ/${1:-$REL}"; }

write_record() {
  local dir="$1" sid="$2" anchor="$3" ref="$4" gd="$5"
  shift 5
  local pins='{}'
  while [ "$#" -ge 2 ]; do
    pins="$(printf '%s' "$pins" | jq --arg k "$1" --arg v "$2" '. + {($k): $v}')"
    shift 2
  done
  mkdir -p "$dir"
  local out="$dir/$sid.json"
  chmod 600 "$out" 2>/dev/null || true
  local pins_file
  pins_file="$(mktemp "$T/write-record.pins.XXXXXX")" || exit 1
  printf '%s\n' "$pins" > "$pins_file" || exit 1
  jq -n --arg sid "$sid" --slurpfile pins "$pins_file" \
        --arg anchor "$anchor" --arg ref "$ref" --arg gd "$gd" \
    '{session_id:$sid, recorded_at:"2026-09-05T00:00:00Z", pins:$pins[0]}
     + (if $ref    == "-" then {} else {anchor_ref:$ref} end)
     + (if $anchor == "-" then {} else {anchor:$anchor}  end)
     + (if $gd     == "-" then {} else {git_dir:$gd}     end)' > "$out"
  rm -f "$pins_file"
  chmod 400 "$out"
}

record_pin()    { jq -r --arg k "$2" '.pins[$k] // ""' "$1"; }
record_anchor() { jq -r '.anchor // ""' "$1"; }

LAST_RC=0
launch() {
  local proj="$1" rec="$2" sid="$3" launcher="$4"
  shift 4
  printf '{"session_id":"%s","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"printf harmless"}}' "$sid" \
    | CLAUDE_PROJECT_DIR="$proj" HIMMEL_HOOK_INTEGRITY_DIR="$rec" \
      node "$launcher" "$@" >"$T/last.out" 2>"$T/last.err"
  LAST_RC=$?
}

expect_allow() {
  if [ "$LAST_RC" -eq 0 ] && absent 'DENY' "$T/last.err"; then
    ok "$1"
  else
    bad "$1 — expected allow, got rc=$LAST_RC err=$(cat "$T/last.err")"
  fi
}

expect_deny() {
  if [ "$LAST_RC" -ne 2 ] || ! grep -q 'DENY' "$T/last.err"; then
    bad "$1 — expected rc=2 + DENY, got rc=$LAST_RC err=$(cat "$T/last.err")"
    return
  fi
  if [ "$#" -ge 2 ] && ! grep -qF "$2" "$T/last.err"; then
    bad "$1 — DENY did not name '$2': $(cat "$T/last.err")"
    return
  fi
  ok "$1"
}

expect_pin() {
  local got; got="$(record_pin "$1" "$2")"
  if [ "$got" = "$3" ]; then ok "$4"; else bad "$4 — pin is '$got', expected '$3'"; fi
}

expect_anchor() {
  local got; got="$(record_anchor "$1")"
  if [ "$got" = "$2" ]; then ok "$3"; else bad "$3 — anchor is '$got', expected '$2'"; fi
}

fx_commit_path() {
  guard_write "$FX_PROJ/$1" "$2"
  git -C "$FX_PROJ" add -A
  git -C "$FX_PROJ" commit -q -m "$3"
  git -C "$FX_PROJ" rev-parse HEAD
}

OLDER='disk bytes are older than the pinned blob on the anchor line'
OFFLINE='disk bytes are not on the first-parent anchor line within 256 commits'
PINOFF='pinned blob is not on the first-parent anchor line within 256 commits'

expect_record_same() {
  # read-sink-ok: every caller passes a record the suite wrote under its own mktemp dir
  if [ "$1" = "$(cat "$2")" ]; then ok "$3"; else bad "$3 — the record changed to $(cat "$2")"; fi
}

fixture r1
A1="$(fx_commit A c1)"; fx_publish "$A1"; BLOB_A1="$(fx_blob)"
B1="$(fx_commit B c2)"; fx_publish "$B1"; BLOB_B1="$(fx_blob)"
R1="$FX_OUT/s1.json"
write_record "$FX_OUT" s1 "$A1" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A1"
launch "$FX_PROJ" "$FX_OUT" s1 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 1: a behind pin whose disk bytes are the anchor tip is allowed"
expect_pin "$R1" "$REL" "$BLOB_B1" "row 1: the pin was advanced on disk"
expect_anchor "$R1" "$B1" "row 1: the anchor was advanced on disk"

printf 'not a hook at all\n' > "$FX_PROJ/$REL"
write_record "$FX_OUT" s2 "$A1" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A1"
launch "$FX_PROJ" "$FX_OUT" s2 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 2: arbitrary on-disk bytes are denied" "$OFFLINE"

guard_write "$FX_PROJ/$REL" A
launch "$FX_PROJ" "$FX_OUT" s1 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 3: after the advancement, the OLD content is denied" "$OLDER"

fixture r4
A4="$(fx_commit A c1)"; fx_publish "$A4"
B4="$(fx_commit B c2)"; fx_publish "$B4"; BLOB_B4="$(fx_blob)"
fx_publish "$A4"
guard_write "$FX_PROJ/$REL" A
write_record "$FX_OUT" s4 "$B4" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_B4"
launch "$FX_PROJ" "$FX_OUT" s4 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 4: an origin rewound below the anchor is denied" 'anchor rewind'

fixture r5
A5="$(fx_commit A c1)"; fx_publish "$A5"
B5="$(fx_commit B c2)"; fx_publish "$B5"
C5="$(fx_commit C c3)"; fx_publish "$C5"; BLOB_C5="$(fx_blob)"
fx_publish "$B5"
guard_write "$FX_PROJ/$REL" B
write_record "$FX_OUT" s5 "$C5" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_C5"
launch "$FX_PROJ" "$FX_OUT" s5 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 5: A-B-C then a rewind to B is denied" 'anchor rewind'

fixture r6
fx_commit X c0 >/dev/null; fx_publish HEAD
A6="$(fx_commit A c1)"; fx_publish "$A6"; BLOB_A6="$(fx_blob)"
B6="$(fx_commit B c2)"; fx_publish "$B6"; BLOB_B6="$(fx_blob)"
R6="$FX_OUT/s6.json"
write_record "$FX_OUT" s6 "$A6" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A6"
launch "$FX_PROJ" "$FX_OUT" s6 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 6: a feature-behind pin on a linear history is allowed"
expect_pin "$R6" "$REL" "$BLOB_B6" "row 6: the behind pin was advanced"

fixture r7
C07="$(fx_commit X c0)"; fx_publish "$C07"
C17="$(fx_commit A c1)"; BLOB_A7="$(fx_blob)"
git -C "$FX_PROJ" checkout -q -b feat "$C07"
guard_write "$FX_PROJ/$REL" B
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m f1
git -C "$FX_PROJ" checkout -q "$FX_BR"
git -C "$FX_PROJ" merge -q --no-ff -X theirs feat -m 'merge feat' >/dev/null 2>&1
M7="$(git -C "$FX_PROJ" rev-parse HEAD)"
fx_publish "$M7"
BLOB_B7="$(fx_blob)"
R7="$FX_OUT/s7.json"
write_record "$FX_OUT" s7 "$C17" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A7"
launch "$FX_PROJ" "$FX_OUT" s7 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 7: a behind pin under a --no-ff TREESAME merge is allowed"
expect_pin "$R7" "$REL" "$BLOB_B7" "row 7: the pin was advanced across the merge"

fixture r8
A8="$(fx_commit A c1)"; fx_publish "$A8"; BLOB_A8="$(fx_blob)"
printf 'unrelated\n' > "$FX_PROJ/other.txt"
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m d1
D8="$(git -C "$FX_PROJ" rev-parse HEAD)"; fx_publish "$D8"
guard_write "$FX_PROJ/$REL" F
R8="$FX_OUT/s8.json"
write_record "$FX_OUT" s8 "$A8" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A8"
launch "$FX_PROJ" "$FX_OUT" s8 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 8: an unmerged change F on this branch is denied" "$OFFLINE"
expect_pin "$R8" "$REL" "$BLOB_A8" "row 8: the record is unchanged after the deny"
expect_anchor "$R8" "$A8" "row 8: the anchor is unchanged after the deny"

fixture r9
A9="$(fx_commit A c1)"; fx_publish "$A9"
git -C "$FX_PROJ" checkout -q -b feat
guard_write "$FX_PROJ/$REL" F
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m f1
BLOB_F9="$(fx_blob)"
git -C "$FX_PROJ" checkout -q "$FX_BR"
printf 'unrelated\n' > "$FX_PROJ/other.txt"
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m d1
D9="$(git -C "$FX_PROJ" rev-parse HEAD)"; fx_publish "$D9"
guard_write "$FX_PROJ/$REL" A
R9="$FX_OUT/s9.json"
write_record "$FX_OUT" s9 "$A9" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_F9"
launch "$FX_PROJ" "$FX_OUT" s9 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 9: an ahead pin restored to older bytes is denied" 'pinned blob is not on the anchor line'
expect_pin "$R9" "$REL" "$BLOB_F9" "row 9: the ahead pin is not advanced"

fixture r10
guard_write "$FX_PROJ/$REL" A
printf 'x\n' > "$FX_PROJ/other.txt"
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m c0
printf 'y\n' > "$FX_PROJ/other.txt"
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m c1
C110="$(git -C "$FX_PROJ" rev-parse HEAD)"; fx_publish "$C110"
BLOB_A10="$(fx_blob)"
TREE10="$(git -C "$FX_PROJ" rev-parse "$C110^{tree}")"
git -C "$FX_PROJ" checkout -q -b tamper
guard_write "$FX_PROJ/$REL" TAMPERED
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m ct
TREE10T="$(git -C "$FX_PROJ" rev-parse "HEAD^{tree}")"
BLOB_T10="$(fx_blob)"
git -C "$FX_PROJ" checkout -q "$FX_BR"
guard_write "$FX_PROJ/$REL" TAMPERED
git -C "$FX_PROJ" replace "$TREE10" "$TREE10T"
forged="$(cd /tmp && git --git-dir="$FX_GIT" rev-parse --verify --quiet "$C110:$REL")"
fenced="$(cd /tmp && GIT_NO_REPLACE_OBJECTS=1 git --git-dir="$FX_GIT" rev-parse --verify --quiet "$C110:$REL")"
if [ "$forged" = "$BLOB_T10" ] && [ "$fenced" = "$BLOB_A10" ]; then
  ok "row 10: control — refs/replace really would forge the tip without the fence"
else
  bad "row 10: control — replace fixture is not exercising the fence (forged=$forged fenced=$fenced)"
fi
write_record "$FX_OUT" s10 "$C110" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A10"
launch "$FX_PROJ" "$FX_OUT" s10 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 10: a refs/replace-forged tip is denied (GIT_NO_REPLACE_OBJECTS=1)" "$OFFLINE"
walk10() {
  (cd "$T" && git --git-dir="$FX_GIT" log --first-parent --diff-merges=first-parent --no-renames --raw --no-abbrev \
    --format='commit %H' -n 256 "$C110" -- ":(top)$REL")
}
unfenced10="$(walk10 | grep -c "$BLOB_T10")"
fenced10="$(GIT_NO_REPLACE_OBJECTS=1 walk10 | grep -c "$BLOB_T10")"
if [ "$unfenced10" -ge 1 ] && [ "$fenced10" -eq 0 ]; then
  ok "row 10: control — the anchor-line walk lists the forged blob only without the fence"
else
  bad "row 10: control — the walk does not depend on the fence (unfenced=$unfenced10 fenced=$fenced10)"
fi

R11D="$T/r11"
mkdir -p "$R11D/real/scripts/hooks" "$R11D/project/scripts/hooks" "$R11D/out"
git -C "$R11D/real" init -q -b main
git -C "$R11D/real" config user.email t@t
git -C "$R11D/real" config user.name t
guard_write "$R11D/real/$REL" A
git -C "$R11D/real" add -A
git -C "$R11D/real" commit -q -m c1
A11="$(git -C "$R11D/real" rev-parse HEAD)"
BLOB_A11="$(git -C "$R11D/real" hash-object "$R11D/real/$REL")"
git -C "$R11D/real" update-ref refs/remotes/origin/main "$A11"
REAL_GIT="$(git -C "$R11D/real" rev-parse --absolute-git-dir)"
git clone -q "$R11D/real" "$R11D/decoy"
git -C "$R11D/decoy" config user.email t@t
git -C "$R11D/decoy" config user.name t
guard_write "$R11D/decoy/$REL" TAMPERED
git -C "$R11D/decoy" add -A
git -C "$R11D/decoy" commit -q -m tampered
DECOY_TIP="$(git -C "$R11D/decoy" rev-parse HEAD)"
git -C "$R11D/decoy" update-ref refs/remotes/origin/main "$DECOY_TIP"
DECOY_GIT="$(git -C "$R11D/decoy" rev-parse --absolute-git-dir)"
guard_write "$R11D/project/$REL" TAMPERED
printf 'gitdir: %s\n' "$DECOY_GIT" > "$R11D/project/.git"
write_record "$R11D/out" s11 "$A11" refs/remotes/origin/main "$REAL_GIT" "$REL" "$BLOB_A11"
launch "$R11D/project" "$R11D/out" s11 "$LAUNCHER" --optional "$R11D/project/$REL"
expect_deny "row 11: a rewritten .git pointer cannot redirect verification" "$OFFLINE"
write_record "$R11D/out" s11c "$A11" refs/remotes/origin/main "$DECOY_GIT" "$REL" "$BLOB_A11"
launch "$R11D/project" "$R11D/out" s11c "$LAUNCHER" --optional "$R11D/project/$REL"
expect_allow "row 11: control — the decoy repo really would have allowed the tampered blob"

fixture r12
A12="$(fx_commit A c1)"; fx_publish "$A12"; BLOB_A12="$(fx_blob)"
fx_commit B c2 >/dev/null; fx_publish HEAD
R12="$FX_OUT/s12.json"
write_record "$FX_OUT" s12 - - - "$REL" "$BLOB_A12"
launch "$FX_PROJ" "$FX_OUT" s12 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 12: a legacy record still denies an ordinary mismatched hook"
if grep -qE '^[[:space:]]+at |node:internal' "$T/last.err"; then
  bad "row 12: a stack trace leaked to stderr: $(cat "$T/last.err")"
else
  ok "row 12: the legacy deny carries no stack trace"
fi
expect_pin "$R12" "$REL" "$BLOB_A12" "row 12: the legacy record is unchanged"

write_record "$FX_OUT" s13 "$A12" refs/remotes/origin/nope "$FX_GIT" "$REL" "$BLOB_A12"
launch "$FX_PROJ" "$FX_OUT" s13 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 13: an unresolvable anchor_ref is denied" 'could not be resolved'

fixture h1
H1A="$(fx_commit A c1)"; fx_publish "$H1A"; BLOB_H1A="$(fx_blob)"
H1B="$(fx_commit B c2)"; fx_publish "$H1B"; BLOB_H1B="$(fx_blob)"
H1C="$(fx_commit C c3)"; fx_publish "$H1C"
guard_write "$FX_PROJ/$REL" B
RH1="$FX_OUT/h1.json"
write_record "$FX_OUT" h1 "$H1A" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_H1A"
launch "$FX_PROJ" "$FX_OUT" h1 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "R13149-1: race — disk B, tip C, pin A on the first-parent line is allowed"
expect_pin "$RH1" "$REL" "$BLOB_H1B" "R13149-1: the pin moved to B"
expect_anchor "$RH1" "$H1C" "R13149-1: the anchor moved to the tip C"
mkdir -p "$T/gitstub"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\nexit 1\n' "$T/gitstub.log" > "$T/gitstub/git"
chmod +x "$T/gitstub/git"
: > "$T/gitstub.log"
write_record "$FX_OUT" h1ctl "$H1A" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_H1A"
PATH="$T/gitstub:$PATH" launch "$FX_PROJ" "$FX_OUT" h1ctl "$LAUNCHER" --optional "$FX_PROJ/$REL"
if [ -s "$T/gitstub.log" ]; then
  ok "R13149-9 control: a drifted pin reaches the git stub"
else
  bad "R13149-9 control: the git stub was never called on the mismatch path"
fi
: > "$T/gitstub.log"
PATH="$T/gitstub:$PATH" launch "$FX_PROJ" "$FX_OUT" h1 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "R13149-9: the re-pinned hook is allowed again"
if [ ! -s "$T/gitstub.log" ]; then
  ok "R13149-9: pin equal to disk spawns no git"
else
  bad "R13149-9: git was spawned on the fast path: $(cat "$T/gitstub.log")"
fi

fixture h2
RX='scripts/hooks/X.sh'
RY='scripts/hooks/Y.sh'
guard_write "$FX_PROJ/$RX" A
H2A="$(fx_commit_path "$RY" A c1)"; fx_publish "$H2A"
BLOB_H2XA="$(fx_blob "$RX")"; BLOB_H2YA="$(fx_blob "$RY")"
fx_commit_path "$RX" B c2 >/dev/null
H2B="$(fx_commit_path "$RY" B c3)"; fx_publish "$H2B"
H2C="$(fx_commit_path "$RX" C c4)"; fx_publish "$H2C"
guard_write "$FX_PROJ/$RX" B
write_record "$FX_OUT" h2 "$H2A" "$FX_REF" "$FX_GIT" "$RX" "$BLOB_H2XA" "$RY" "$BLOB_H2YA"
launch "$FX_PROJ" "$FX_OUT" h2 "$LAUNCHER" --optional "$FX_PROJ/$RY"
expect_allow "R13149-2: race, two hooks — Y (unchanged since B) re-pins at the tip"
launch "$FX_PROJ" "$FX_OUT" h2 "$LAUNCHER" --optional "$FX_PROJ/$RX"
expect_allow "R13149-2: race, two hooks — X at B is still allowed after the anchor moved to C"

fixture h31
RG='scripts/hooks/g[1].sh'
RGS='scripts/hooks/g1.sh'
H31A="$(fx_commit_path "$RG" A c1)"; fx_publish "$H31A"; BLOB_H31A="$(fx_blob "$RG")"
fx_commit_path "$RGS" SIBLING c2 >/dev/null
fx_commit_path "$RG" B c3 >/dev/null
H31C="$(fx_commit_path "$RG" C c4)"; fx_publish "$H31C"
guard_write "$FX_PROJ/$RG" SIBLING
write_record "$FX_OUT" h31 "$H31A" "$FX_REF" "$FX_GIT" "$RG" "$BLOB_H31A"
launch "$FX_PROJ" "$FX_OUT" h31 "$LAUNCHER" --optional "$FX_PROJ/$RG"
expect_deny "R13149-31: bytes of a sibling the hook's name globs are denied" "$OFFLINE"
expect_pin "$FX_OUT/h31.json" "$RG" "$BLOB_H31A" "R13149-31: the pin is unchanged"
guard_write "$FX_PROJ/$RG" B
launch "$FX_PROJ" "$FX_OUT" h31 "$LAUNCHER" --optional "$FX_PROJ/$RG"
expect_allow "R13149-31 control: the bracket-named hook's own line version is allowed"

fixture h32
RD='scripts/hooks/d.sh'
H32A="$(fx_commit_path "$RD" A c1)"; fx_publish "$H32A"; BLOB_H32A="$(fx_blob "$RD")"
git -C "$FX_PROJ" rm -q "$RD"
mkdir -p "$FX_PROJ/$RD"
fx_commit_path "$RD/inner.sh" INNER c2 >/dev/null
git -C "$FX_PROJ" rm -q -r "$RD"
mkdir -p "$FX_PROJ/scripts/hooks"
H32C="$(fx_commit_path "$RD" C c3)"; fx_publish "$H32C"
guard_write "$FX_PROJ/$RD" INNER
if [ -n "$(git -C "$FX_PROJ" rev-parse --verify --quiet "$H32C~1:$RD/inner.sh")" ] \
  && [ "$(fx_blob "$RD")" = "$(git -C "$FX_PROJ" rev-parse "$H32C~1:$RD/inner.sh")" ]; then
  ok "R13149-32 control: the disk bytes are a descendant's bytes on the line"
else
  bad "R13149-32 control: the fixture holds no descendant blob on the line"
fi
write_record "$FX_OUT" h32 "$H32A" "$FX_REF" "$FX_GIT" "$RD" "$BLOB_H32A"
launch "$FX_PROJ" "$FX_OUT" h32 "$LAUNCHER" --optional "$FX_PROJ/$RD"
expect_deny "R13149-32: bytes of a file under a directory that once had the hook's name are denied" "$OFFLINE"
expect_pin "$FX_OUT/h32.json" "$RD" "$BLOB_H32A" "R13149-32: the pin is unchanged"
BLOB_H32I="$(fx_blob "$RD")"
RS='scripts/hooks/s.sh'
# shellcheck disable=SC2016 # literal shell text for the fixture, expanded by its reader
printf '#!/usr/bin/env bash\n. "$(dirname "${BASH_SOURCE[0]}")/d.sh"\nexit 0\n' > "$FX_PROJ/$RS"
write_record "$FX_OUT" h32lib "$H32A" "$FX_REF" "$FX_GIT" "$RS" "$(fx_blob "$RS")"
launch "$FX_PROJ" "$FX_OUT" h32lib "$LAUNCHER" --optional "$FX_PROJ/$RS"
expect_deny "R13149-32: an unpinned lib at a descendant's bytes is not adopted" 'it is on no commit of the anchor line'
expect_pin "$FX_OUT/h32lib.json" "$RD" "" "R13149-32: the refused lib stays unpinned"
guard_write "$FX_PROJ/$RD" A
launch "$FX_PROJ" "$FX_OUT" h32lib "$LAUNCHER" --optional "$FX_PROJ/$RS"
expect_allow "R13149-32 control: the same lib at its own line version is adopted"
expect_pin "$FX_OUT/h32lib.json" "$RD" "$BLOB_H32A" "R13149-32 control: the adopted lib's pin is persisted"
guard_write "$FX_PROJ/$RD" C
write_record "$FX_OUT" h32pin "$H32A" "$FX_REF" "$FX_GIT" "$RD" "$BLOB_H32I"
launch "$FX_PROJ" "$FX_OUT" h32pin "$LAUNCHER" --optional "$FX_PROJ/$RD"
expect_deny "R13149-32: a pin at a descendant's bytes does not re-pin to the tip" 'pinned blob is not on the anchor line'

fixture h3
H3A="$(fx_commit A c1)"; fx_publish "$H3A"
H3B="$(fx_commit B c2)"; fx_publish "$H3B"; BLOB_H3B="$(fx_blob)"
H3C="$(fx_commit C c3)"; fx_publish "$H3C"
guard_write "$FX_PROJ/$REL" A
write_record "$FX_OUT" h3 "$H3B" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_H3B"
launch "$FX_PROJ" "$FX_OUT" h3 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "R13149-3: downgrade — disk A below pin B is denied" "$OLDER"
expect_pin "$FX_OUT/h3.json" "$REL" "$BLOB_H3B" "R13149-3: the pin is unchanged"

fixture h4
H4A="$(fx_commit A c1)"; fx_publish "$H4A"; BLOB_H4A="$(fx_blob)"
git -C "$FX_PROJ" checkout -q -b side
H4S="$(fx_commit S s1)"
git -C "$FX_PROJ" checkout -q "$FX_BR"
git -C "$FX_PROJ" merge -q --no-ff -s ours side -m 'merge side' >/dev/null 2>&1
fx_publish HEAD
if [ "$H4S" != "$H4A" ] && git -C "$FX_PROJ" merge-base --is-ancestor "$H4S" "$FX_REF"; then
  ok "R13149-4: control — the side commit is merged into the anchor"
else
  bad "R13149-4: control — the side commit is not in the anchor's history"
fi
guard_write "$FX_PROJ/$REL" S
write_record "$FX_OUT" h4 "$H4A" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_H4A"
launch "$FX_PROJ" "$FX_OUT" h4 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "R13149-4: side-branch-only bytes are denied" "$OFFLINE"
expect_pin "$FX_OUT/h4.json" "$REL" "$BLOB_H4A" "R13149-4: the pin is unchanged"

fixture h5
H5A="$(fx_commit A c1)"; fx_publish "$H5A"; BLOB_H5A="$(fx_blob)"
fx_commit B c2 >/dev/null; fx_publish HEAD
guard_write "$FX_PROJ/$REL" UNCOMMITTED
write_record "$FX_OUT" h5 "$H5A" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_H5A"
before_h5="$(cat "$FX_OUT/h5.json")"
launch "$FX_PROJ" "$FX_OUT" h5 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "R13149-5: uncommitted bytes are denied" "$OFFLINE"
expect_record_same "$before_h5" "$FX_OUT/h5.json" "R13149-5: the record is unchanged"

fixture h6
H6A="$(fx_commit A c1)"; fx_publish "$H6A"; BLOB_H6A="$(fx_blob)"
fx_commit B c2 >/dev/null
for i in $(seq 1 257); do
  guard_write "$FX_PROJ/$REL" "W$i"
  git -C "$FX_PROJ" commit -q -a -m "w$i"
done
fx_publish HEAD
guard_write "$FX_PROJ/$REL" B
write_record "$FX_OUT" h6 "$H6A" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_H6A"
before_h6="$(cat "$FX_OUT/h6.json")"
launch "$FX_PROJ" "$FX_OUT" h6 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "R13149-6: bytes more than 256 path-changing commits below the tip are denied" "$OFFLINE"
expect_record_same "$before_h6" "$FX_OUT/h6.json" "R13149-6: the record is unchanged"

fixture h7
H7A="$(fx_commit A c1)"; fx_publish "$H7A"
git -C "$FX_PROJ" checkout -q -b feat
fx_commit F f1 >/dev/null; BLOB_H7F="$(fx_blob)"
git -C "$FX_PROJ" checkout -q "$FX_BR"
fx_commit Z c2 >/dev/null; fx_publish HEAD
guard_write "$FX_PROJ/$REL" A
write_record "$FX_OUT" h7 "$H7A" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_H7F"
launch "$FX_PROJ" "$FX_OUT" h7 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "R13149-7: an ahead pin whose disk was restored below the moved tip is denied" "$PINOFF"
expect_pin "$FX_OUT/h7.json" "$REL" "$BLOB_H7F" "R13149-7: the ahead pin is unchanged"

fixture h8
H8A="$(fx_commit A c1)"; fx_publish "$H8A"; BLOB_H8A="$(fx_blob)"
H8B="$(fx_commit B c2)"; fx_publish "$H8B"
H8C="$(fx_commit C c3)"; fx_publish "$H8C"
git -C "$FX_PROJ" checkout -q -b b2 "$H8B"
H8B2="$(fx_commit D d1)"; fx_publish "$H8B2"
guard_write "$FX_PROJ/$REL" B
write_record "$FX_OUT" h8 "$H8C" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_H8A"
before_h8="$(cat "$FX_OUT/h8.json")"
launch "$FX_PROJ" "$FX_OUT" h8 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "R13149-8: a rewind on the walk path is denied" 'anchor rewind'
expect_record_same "$before_h8" "$FX_OUT/h8.json" "R13149-8: the record is unchanged"

fixture h27
H27P="$(fx_commit P c1)"; fx_publish "$H27P"; BLOB_H27P="$(fx_blob)"
fx_commit X c2 >/dev/null
fx_commit P c3 >/dev/null
fx_commit Y c4 >/dev/null; fx_publish HEAD
guard_write "$FX_PROJ/$REL" X
write_record "$FX_OUT" h27 "$H27P" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_H27P"
launch "$FX_PROJ" "$FX_OUT" h27 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "R13149-27: bytes below a later return of the pinned bytes are denied" "$OLDER"
expect_pin "$FX_OUT/h27.json" "$REL" "$BLOB_H27P" "R13149-27: the pin is unchanged"

fixture h28
H28A="$(fx_commit A c1)"; fx_publish "$H28A"; BLOB_H28A="$(fx_blob)"
fx_commit B regression >/dev/null; BLOB_H28B="$(fx_blob)"
fx_commit C fix >/dev/null; fx_publish HEAD
guard_write "$FX_PROJ/$REL" B
write_record "$FX_OUT" h28 "$H28A" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_H28A"
launch "$FX_PROJ" "$FX_OUT" h28 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "R13149-28: a superseded main-line version above the pin is allowed (I1 residual)"
expect_pin "$FX_OUT/h28.json" "$REL" "$BLOB_H28B" "R13149-28: the pin moved to the superseded B"

# shellcheck source=../lib/host-caps.sh
. "$REPO_ROOT/scripts/lib/host-caps.sh"
if ! host_can_deny_write; then
  host_skip "row 14: a read-only directory does not stop a write on this host"
else
  fixture r14
  A14="$(fx_commit A c1)"; fx_publish "$A14"; BLOB_A14="$(fx_blob)"
  B14="$(fx_commit B c2)"; fx_publish "$B14"
  R14="$FX_OUT/s14.json"
  write_record "$FX_OUT" s14 "$A14" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A14"
  before14="$(cat "$R14")"
  chmod 500 "$FX_OUT"
  launch "$FX_PROJ" "$FX_OUT" s14 "$LAUNCHER" --optional "$FX_PROJ/$REL"
  expect_deny "row 14: an unwritable pin directory denies rather than allowing"
  if grep -qE 'could not persist the re-pin under|could not take the record lock at' "$T/last.err"; then
    ok "row 14: the deny names the pin directory or the lock it could not take"
  else
    bad "row 14: the deny named neither the pin dir nor the lock: $(cat "$T/last.err")"
  fi
  chmod 700 "$FX_OUT"
  if [ "$before14" = "$(cat "$R14")" ]; then
    ok "row 14: the record content is unchanged"
  else
    bad "row 14: the record was modified despite the deny"
  fi
fi

fixture r15
cp "$RECORDER" "$FX_PROJ/scripts/hooks/record-hook-integrity.sh"
chmod +x "$FX_PROJ/scripts/hooks/record-hook-integrity.sh"
cp "$REPO_ROOT/scripts/hooks/hook-integrity-lock.sh" "$FX_PROJ/scripts/hooks/hook-integrity-lock.sh" \
  || bad "row 15 fixture: could not stage the lock lib the recorder verifies-then-sources"
guard_write "$FX_PROJ/$REL" A
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m c1
A15="$(git -C "$FX_PROJ" rev-parse HEAD)"; fx_publish "$A15"
REC_REL='scripts/hooks/record-hook-integrity.sh'
STALE='0000000000000000000000000000000000000000'
R15="$FX_OUT/s15.json"
write_record "$FX_OUT" s15 - - - "$REC_REL" "$STALE"
launch "$FX_PROJ" "$FX_OUT" s15 "$LAUNCHER" --optional "$FX_PROJ/$REC_REL"
expect_allow "row 15a: bootstrap — a legacy record lets the tip-matching recorder run"
if jq -e 'has("anchor_ref") and has("anchor") and has("git_dir")' "$R15" >/dev/null 2>&1; then
  ok "row 15b: the recorder replaced the legacy record with a v2 one"
else
  bad "row 15b: the published record is still legacy (expected until record-hook-integrity.sh emits schema v2): $(cat "$R15")"
fi
if jq -e '(.lock_unverified // false) | not' "$R15" >/dev/null 2>&1; then
  ok "row 15c: the recorder vouched for the fixture's lock lib and published under the lock"
else
  bad "row 15c: the recorder fell back to its lock-free path — the fixture lost the lock lib: $(cat "$R15")"
fi

printf '\n# locally modified, never committed\n' >> "$FX_PROJ/$REC_REL"
write_record "$FX_OUT" s16 - - - "$REC_REL" "$STALE"
launch "$FX_PROJ" "$FX_OUT" s16 "$LAUNCHER" --optional "$FX_PROJ/$REC_REL"
expect_deny "row 16: bootstrap is tip-equality, not a blanket pass for the recorder"

fixture r17
A17="$(fx_commit A c1)"; fx_publish "$A17"; BLOB_A17="$(fx_blob)"
STUB="$T/stub-bin"
MARKER="$T/git-was-called"
mkdir -p "$STUB"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\nexit 1\n' "$MARKER" > "$STUB/git"
chmod +x "$STUB/git"
write_record "$FX_OUT" s17 "$A17" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A17"
printf '{"session_id":"s17","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"printf harmless"}}' \
  | CLAUDE_PROJECT_DIR="$FX_PROJ" HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" PATH="$STUB:$PATH" \
    node "$LAUNCHER" --optional "$FX_PROJ/$REL" >"$T/last.out" 2>"$T/last.err"
LAST_RC=$?
expect_allow "row 17: a correctly-pinned guard runs with a failing git stub first on PATH"
if [ -e "$MARKER" ]; then
  bad "row 17: the fast path spawned git: $(cat "$MARKER")"
else
  ok "row 17: the fast path spawned no git at all (stub marker never written)"
fi

fixture r18
A18="$(fx_commit A c1)"; fx_publish "$A18"; BLOB_A18="$(fx_blob)"
fx_commit B c2 >/dev/null; fx_publish HEAD
EMPTY_BIN="$T/empty-bin"
mkdir -p "$EMPTY_BIN"
NODE_BIN="$(command -v node)"
write_record "$FX_OUT" s18 "$A18" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A18"
printf '{"session_id":"s18","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"printf harmless"}}' \
  | CLAUDE_PROJECT_DIR="$FX_PROJ" HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" PATH="$EMPTY_BIN" \
    "$NODE_BIN" "$LAUNCHER" --optional "$FX_PROJ/$REL" >"$T/last.out" 2>"$T/last.err"
LAST_RC=$?
expect_deny "row 18: git absent on the mismatch path denies without crashing" 'git is unavailable'

fixture r19 master
A19="$(fx_commit A c1)"; fx_publish "$A19"; BLOB_A19="$(fx_blob)"
B19="$(fx_commit B c2)"; fx_publish "$B19"; BLOB_B19="$(fx_blob)"
R19="$FX_OUT/s19.json"
write_record "$FX_OUT" s19 "$A19" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A19"
launch "$FX_PROJ" "$FX_OUT" s19 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 19: a master-default project advances the same way"
expect_pin "$R19" "$REL" "$BLOB_B19" "row 19: the master-default pin was advanced"

fixture r20
A20="$(fx_commit A c1)"; fx_publish "$A20"; BLOB_A20="$(fx_blob)"
B20="$(fx_commit B c2)"; fx_publish "$B20"; BLOB_B20="$(fx_blob)"
R20="$FX_OUT/s20.json"
write_record "$FX_OUT" s20 "$A20" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A20"
launch "$FX_PROJ" "$FX_OUT" s20 "$LAUNCHER" --chain --lifecycle "$FX_PROJ/$REL"
expect_pin "$R20" "$REL" "$BLOB_B20" "row 20: the --lifecycle chain re-pins synchronously"
expect_anchor "$R20" "$B20" "row 20: the --lifecycle chain advanced the anchor"

fixture r21
guard_write "$FX_PROJ/$REL" A
guard_write "$FX_PROJ/$REL2" A
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m c1
A21="$(git -C "$FX_PROJ" rev-parse HEAD)"; fx_publish "$A21"
BLOB1_A21="$(fx_blob "$REL")"; BLOB2_A21="$(fx_blob "$REL2")"
guard_write "$FX_PROJ/$REL" B
guard_write "$FX_PROJ/$REL2" B
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m c2
B21="$(git -C "$FX_PROJ" rev-parse HEAD)"; fx_publish "$B21"
BLOB1_B21="$(fx_blob "$REL")"; BLOB2_B21="$(fx_blob "$REL2")"
R21="$FX_OUT/s21.json"
write_record "$FX_OUT" s21 "$A21" "$FX_REF" "$FX_GIT" "$REL" "$BLOB1_A21" "$REL2" "$BLOB2_A21"
launch "$FX_PROJ" "$FX_OUT" s21 "$LAUNCHER" --chain "$FX_PROJ/$REL" "$FX_PROJ/$REL2"
expect_allow "row 21: a chain advances every pinned member it runs"
expect_pin "$R21" "$REL"  "$BLOB1_B21" "row 21: the first chain member's pin advanced"
expect_pin "$R21" "$REL2" "$BLOB2_B21" "row 21: the second chain member's pin advanced"
expect_anchor "$R21" "$B21" "row 21: the anchor settled on the tip"
if jq -e . "$R21" >/dev/null 2>&1; then
  ok "row 21: the record is still valid JSON after two advancements"
else
  bad "row 21: the record is not valid JSON after two advancements"
fi

fixture r22
A22="$(fx_commit A c1)"; fx_publish "$A22"; BLOB_A22="$(fx_blob)"
B22="$(fx_commit B c2)"; fx_publish "$B22"; BLOB_B22="$(fx_blob)"
SIBLING='1111111111111111111111111111111111111111'
R22="$FX_OUT/s22.json"
write_record "$FX_OUT" s22 "$A22" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A22" "$REL2" "$SIBLING"
launch "$FX_PROJ" "$FX_OUT" s22 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 22: advancing one pin with a sibling pin present"
expect_pin "$R22" "$REL"  "$BLOB_B22" "row 22: our pin advanced"
expect_pin "$R22" "$REL2" "$SIBLING"  "row 22: the sibling pin survived the merge"

proc_start() { [ ! -r "/proc/$1/stat" ] || awk '{ sub(/^.*\) /, ""); print $20 }' "/proc/$1/stat"; }

dead_pid() {
  local p
  bash -c 'exit 0' &
  p=$!
  wait "$p" 2>/dev/null
  printf '%s' "$p"
}

fixture r23
A23="$(fx_commit A c1)"; fx_publish "$A23"; BLOB_A23="$(fx_blob)"
fx_commit B c2 >/dev/null; fx_publish HEAD
R23="$FX_OUT/s23.json"
write_record "$FX_OUT" s23 "$A23" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A23"
before23="$(cat "$R23")"
LOCK23="$R23.lock"
mkdir -p "$LOCK23"
printf 'pid=%s\npid_namespace=posix\nstart_time=%s\n' "$$" "$(proc_start $$)" > "$LOCK23/owner"
touch -t 202001010000 "$LOCK23" || bad "row 23: the lock could not be dated 2020"
launch "$FX_PROJ" "$FX_OUT" s23 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 23: a LIVE lock owner is never reclaimed, however old the lock" "could not take the record lock at $LOCK23"
if [ "$before23" = "$(cat "$R23")" ]; then
  ok "row 23: the record is unchanged while another owner holds the lock"
else
  bad "row 23: the record changed under a held lock"
fi
rm -rf "$LOCK23"

fixture r24
A24="$(fx_commit A c1)"; fx_publish "$A24"; BLOB_A24="$(fx_blob)"
fx_commit B c2 >/dev/null; fx_publish HEAD
R24="$FX_OUT/s24.json"
write_record "$FX_OUT" s24 "$A24" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A24"
LOCK24="$R24.lock"
mkdir -p "$LOCK24"
printf 'pid=%s\npid_namespace=other\nstart_time=\n' "$(dead_pid)" > "$LOCK24/owner"
launch "$FX_PROJ" "$FX_OUT" s24 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 24: a foreign pid_namespace lock is denied, not reclaimed" 'could not take the record lock at'
if [ -d "$LOCK24" ]; then
  ok "row 24: the foreign-namespace lock is still held"
else
  bad "row 24: the foreign-namespace lock was reclaimed"
fi
rm -rf "$LOCK24"

mkdir -p "$LOCK24"
printf 'pid=1\npid_namespace=posix\nstart_time=\n' > "$LOCK24/owner"
launch "$FX_PROJ" "$FX_OUT" s24 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 24b: a lock owned by another user's live pid is not reclaimed" 'could not take the record lock at'
if [ -d "$LOCK24" ]; then
  ok "row 24b: the EPERM lock is still held"
else
  bad "row 24b: the EPERM lock was reclaimed"
fi
rm -rf "$LOCK24"

fixture r25
A25="$(fx_commit A c1)"; fx_publish "$A25"; BLOB_A25="$(fx_blob)"
B25="$(fx_commit B c2)"; fx_publish "$B25"; BLOB_B25="$(fx_blob)"
R25="$FX_OUT/s25.json"
write_record "$FX_OUT" s25 "$A25" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A25"
DEAD_PID="$(dead_pid)"
LOCK25="$R25.lock"
mkdir -p "$LOCK25"
printf 'pid=%s\npid_namespace=posix\nstart_time=\n' "$DEAD_PID" > "$LOCK25/owner"
launch "$FX_PROJ" "$FX_OUT" s25 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 25: a lock whose owner is provably dead is reclaimed"
expect_pin "$R25" "$REL" "$BLOB_B25" "row 25: the advancement completed after the reclaim"

fixture r26
A26="$(fx_commit A c1)"; fx_publish "$A26"; BLOB_A26="$(fx_blob)"
B26="$(fx_commit B c2)"; fx_publish "$B26"; BLOB_B26="$(fx_blob)"
R26="$FX_OUT/s26.json"
write_record "$FX_OUT" s26 "$A26" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A26"
LOCK26="$R26.lock"
mkdir -p "$LOCK26"
printf 'pid=%s\npid_namespace=posix\nstart_time=%s\n' "$$" "$(proc_start $$)" > "$LOCK26/owner"
R26_OUT="$FX_OUT" R26_ANCHOR="$B26" R26_REF="$FX_REF" R26_GIT="$FX_GIT" R26_BLOB="$BLOB_B26" \
  bash -c 'sleep 0.1; chmod 600 "$R26_OUT/s26.json"; jq --arg k "'"$REL"'" --arg v "$R26_BLOB" --arg a "$R26_ANCHOR" ".pins[\$k]=\$v | .anchor=\$a" "$R26_OUT/s26.json" > "$R26_OUT/s26.next" && mv -f "$R26_OUT/s26.next" "$R26_OUT/s26.json"' &
SIBLING_PID=$!
launch "$FX_PROJ" "$FX_OUT" s26 "$LAUNCHER" --optional "$FX_PROJ/$REL"
wait "$SIBLING_PID" 2>/dev/null
expect_allow "row 26: a lock timeout re-reads and honours a sibling's published advancement"
rm -rf "$LOCK26"

if node -e 'const m = require(process.argv[1]); process.exit(m.MUST_RUN_CHAIN_MEMBERS.has("block-write-into-main-checkout.sh") ? 0 : 1);' "$LAUNCHER"; then
  ok "row 27: MUST_RUN_CHAIN_MEMBERS carries block-write-into-main-checkout.sh"
else
  bad "row 27: MUST_RUN_CHAIN_MEMBERS is missing block-write-into-main-checkout.sh"
fi

fixture r28
A28="$(fx_commit A c1)"; fx_publish "$A28"; BLOB_A28="$(fx_blob)"
B28="$(fx_commit B c2)"; fx_publish "$B28"; BLOB_B28="$(fx_blob)"
R28="$FX_OUT/s28.json"
write_record "$FX_OUT" s28 "$A28" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A28"
launch "$FX_PROJ" "$FX_OUT" s28 "$PLUGIN_LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 28: the vendored plugin launcher performs the same advancement"
expect_pin "$R28" "$REL" "$BLOB_B28" "row 28: the plugin launcher advanced the pin"

R29D="$T/r29"
mkdir -p "$R29D"
cat > "$R29D/drive.js" <<'DRV29'
const fs = require('node:fs');
const path = require('node:path');
const mod = require(process.argv[2]);
const lockDir = process.argv[3];
const deadPid = process.argv[4];
const mode = process.argv[5];   // 'gone' | 'recreated'
const liveOwner = `pid=${process.pid}\npid_namespace=posix\nstart_time=\n`;

fs.mkdirSync(lockDir);
fs.writeFileSync(path.join(lockDir, 'owner'), `pid=${deadPid}\npid_namespace=posix\nstart_time=\n`);

const realRename = fs.renameSync;
let raced = false;
fs.renameSync = (from, to) => {
  if (!raced && String(from) === lockDir) {
    raced = true;
    // The concurrent WINNER's full steal, and in 'recreated' mode its re-take.
    const won = `${lockDir}.winner-graveyard`;
    realRename(from, won);
    fs.rmSync(won, { recursive: true, force: true });
    if (mode === 'recreated') {
      fs.mkdirSync(lockDir);
      fs.writeFileSync(path.join(lockDir, 'owner'), liveOwner);
    }
  }
  // The LOSER's own rename. Not stubbed, not short-circuited.
  return realRename(from, to);
};

const reclaimed = mod.reclaimIfDead(lockDir);
fs.renameSync = realRename;
let owner = '';
try {
  owner = fs.readFileSync(path.join(lockDir, 'owner'), 'utf8');
} catch (_e) { /* nothing at the lock path */ }
console.log(JSON.stringify({
  reclaimed,
  raced,                                   // proof the splice ran at all
  lockPresent: fs.existsSync(lockDir),
  winnerLockIntact: owner === liveOwner,   // only the winner ever writes this pid
}));
DRV29
OUT29G="$(node "$R29D/drive.js" "$HOOKS_DIR/hook-integrity.js" "$R29D/gone.json.lock" "$(dead_pid)" gone)"
if [ "$(printf '%s' "$OUT29G" | jq -r '.raced')" = "true" ]; then
  ok "row 29a: the winner really was spliced into the loser's steal (gone)"
else
  bad "row 29a: the splice never fired, so nothing was raced: $OUT29G"
fi
if [ "$(printf '%s' "$OUT29G" | jq -r '.reclaimed')" = "false" ] \
  && [ "$(printf '%s' "$OUT29G" | jq -r '.lockPresent')" = "false" ]; then
  ok "row 29a: a loser whose rename genuinely fails refuses and resurrects nothing"
else
  bad "row 29a: the losing reclaimer did not refuse cleanly: $OUT29G"
fi

OUT29R="$(node "$R29D/drive.js" "$HOOKS_DIR/hook-integrity.js" "$R29D/recreated.json.lock" "$(dead_pid)" recreated)"
if [ "$(printf '%s' "$OUT29R" | jq -r '.raced')" = "true" ]; then
  ok "row 29b: the winner really was spliced in and re-took the lock"
else
  bad "row 29b: the splice never fired, so nothing was raced: $OUT29R"
fi
if [ "$(printf '%s' "$OUT29R" | jq -r '.reclaimed')" = "false" ]; then
  ok "row 29b: a loser whose rename SUCCEEDS against the re-taken lock still refuses"
else
  bad "row 29b: the loser claimed a lock it stole from the live winner: $OUT29R"
fi
if [ "$(printf '%s' "$OUT29R" | jq -r '.winnerLockIntact')" = "true" ]; then
  ok "row 29b: the winner's live lock is put back, not carted off to the graveyard"
else
  bad "row 29b: the loser destroyed the winner's live lock: $OUT29R"
fi

R30D="$T/r30"
mkdir -p "$R30D"
cat > "$R30D/drive.js" <<'DRV30'
const fs = require('node:fs');
const path = require('node:path');
const mod = require(process.argv[2]);
const recordPath = process.argv[3];
const lockDir = `${recordPath}.lock`;

const realWrite = fs.writeFileSync;
fs.writeFileSync = (file, ...rest) => {
  if (typeof file === 'number' || String(file) === path.join(lockDir, 'owner')) {
    const err = new Error('ENOSPC: no space left on device');
    err.code = 'ENOSPC';
    throw err;
  }
  return realWrite(file, ...rest);
};
const first = mod.acquireRecordLock(recordPath);
fs.writeFileSync = realWrite;
const leftover = fs.existsSync(lockDir);
// The harm an owner-less lock does is permanent, so the recovery is the real
// assertion: the very next acquire, with nothing wrong any more, must work.
const second = mod.acquireRecordLock(recordPath);
if (second) mod.releaseRecordLock(second);
console.log(JSON.stringify({ acquired: first !== null, leftover, recovered: second !== null }));
DRV30
OUT30="$(node "$R30D/drive.js" "$HOOKS_DIR/hook-integrity.js" "$R30D/rec.json")"
if [ "$(printf '%s' "$OUT30" | jq -r '.acquired')" = "false" ] && [ "$(printf '%s' "$OUT30" | jq -r '.leftover')" = "false" ]; then
  ok "row 30: an owner-write failure reports failure and leaves no lock directory"
else
  bad "row 30: the failed acquire did not clean up: $OUT30"
fi
if [ "$(printf '%s' "$OUT30" | jq -r '.recovered')" = "true" ]; then
  ok "row 30: the next acquire is not wedged by the failed one"
else
  bad "row 30: the record lock is permanently wedged after an owner-write failure: $OUT30"
fi

R30B="$T/r30b"
mkdir -p "$R30B"
cat > "$R30B/drive.js" <<'DRV30B'
const fs = require('node:fs');
const path = require('node:path');
const mod = require(process.argv[2]);
const recordPath = process.argv[3];
const mode = process.argv[4];
const lockDir = `${recordPath}.lock`;
const ownerFile = path.join(lockDir, 'owner');
const other = `pid=${process.ppid}\npid_namespace=posix\nstart_time=\n`;

if (['fresh', 'old', 'half', 'signed'].includes(mode)) fs.mkdirSync(lockDir);
if (mode === 'half') fs.writeFileSync(ownerFile, 'half');
if (['old', 'half', 'signed'].includes(mode)) fs.utimesSync(lockDir, 1, 1);
const realRmdir = fs.rmdirSync;
fs.rmdirSync = (dir, ...rest) => {
  if (mode === 'signed' && String(dir) === lockDir) fs.writeFileSync(ownerFile, other);
  return realRmdir(dir, ...rest);
};

const realMkdir = fs.mkdirSync;
let met = false;
fs.mkdirSync = (dir, ...rest) => {
  const made = realMkdir(dir, ...rest);
  if (String(dir) === lockDir && !met) {
    met = true;
    if (mode === 'claimed') fs.writeFileSync(ownerFile, other);
    if (mode === 'gone') fs.rmdirSync(lockDir);
  }
  return made;
};
const realOpen = fs.openSync;
fs.openSync = (file, ...rest) => {
  if (mode !== 'full' || String(file) !== ownerFile) return realOpen(file, ...rest);
  fs.writeFileSync(ownerFile, other);
  throw Object.assign(new Error('ENOSPC: no space left on device'), { code: 'ENOSPC' });
};
const realClose = fs.closeSync;
fs.closeSync = (fd) => {
  realClose(fd);
  if (mode === 'unclosed') throw Object.assign(new Error('EIO: i/o error, close'), { code: 'EIO' });
};
const got = mod.acquireRecordLock(recordPath);
const owner = fs.existsSync(ownerFile) ? fs.readFileSync(ownerFile, 'utf8') : '';
const holder = owner === other ? 'other' : owner.startsWith(`pid=${process.pid}\n`) ? 'me' : owner || (fs.existsSync(lockDir) ? 'an empty folder' : 'nobody');
console.log(`met=${met} got=${got !== null} holder=${holder}`);
DRV30B
while IFS='|' read -r mode30 want30 label30; do
  got30="$(node "$R30B/drive.js" "$HOOKS_DIR/hook-integrity.js" "$R30B/$mode30.json" "$mode30" 2>&1)"
  if [ "$got30" = "$want30" ]; then ok "row 30b: $label30"; else bad "row 30b: $label30: want '$want30' got '$got30'"; fi
done <<'ROWS30B'
free|met=true got=true holder=me|a free lock is taken
claimed|met=true got=false holder=other|a caller whose mkdir let two in keeps the lock it has signed
full|met=true got=false holder=other|a failed open never removes the lock that the other caller signed just then
unclosed|met=true got=false holder=nobody|a lock whose owner file fails to close is taken down again
gone|met=true got=true holder=me|a lock folder that the other caller took away again is made anew
fresh|met=false got=false holder=an empty folder|a lock folder made just now and not signed yet stays
old|met=true got=true holder=me|an old lock folder without an owner is left over and is taken
half|met=false got=false holder=half|an old lock folder that is not empty is never taken
signed|met=false got=false holder=other|a left over folder that the other caller signs just then is the other caller's
ROWS30B

R31D="$T/r31"
mkdir -p "$R31D"
printf '{"pins":{},"anchor":"before"}\n' > "$R31D/rec.json"
chmod 400 "$R31D/rec.json"
cat > "$R31D/drive.js" <<'DRV31'
const fs = require('node:fs');
const mod = require(process.argv[2]);
const recordPath = process.argv[3];
const original = fs.readFileSync(recordPath, 'utf8');

// Every rename of the temp file ONTO the record fails; renames of the record
// aside are left alone, so the fallback runs and then fails its second rename.
const realRename = fs.renameSync;
fs.renameSync = (from, to) => {
  if (String(to) === recordPath && String(from).indexOf(`${recordPath}.tmp-`) === 0) {
    const err = new Error('EPERM: operation not permitted');
    err.code = 'EPERM';
    throw err;
  }
  return realRename(from, to);
};
let threw = false;
try {
  mod.persistIntegrityRecord(recordPath, { pins: { 'scripts/hooks/g.sh': 'deadbeef' }, anchor: 'after' });
} catch (_e) {
  threw = true;
}
fs.renameSync = realRename;
const exists = fs.existsSync(recordPath);
console.log(JSON.stringify({
  threw,
  exists,
  unchanged: exists && fs.readFileSync(recordPath, 'utf8') === original,
}));
DRV31
OUT31="$(node "$R31D/drive.js" "$HOOKS_DIR/hook-integrity.js" "$R31D/rec.json")"
if [ "$(printf '%s' "$OUT31" | jq -r '.threw')" = "true" ] && [ "$(printf '%s' "$OUT31" | jq -r '.exists')" = "true" ]; then
  ok "row 31: a failed publish still leaves a record on disk"
else
  bad "row 31: the publish left no record (readers would fail open): $OUT31"
fi
if [ "$(printf '%s' "$OUT31" | jq -r '.unchanged')" = "true" ]; then
  ok "row 31: the restored record is the incumbent one, byte for byte"
else
  bad "row 31: the record on disk is not the incumbent: $OUT31"
fi

fixture r32
A32="$(fx_commit A c1)"; fx_publish "$A32"; BLOB_A32="$(fx_blob)"
fx_commit B c2 >/dev/null; fx_publish HEAD
SLOW_BIN="$T/slow-bin"
mkdir -p "$SLOW_BIN"
printf '#!/usr/bin/env bash\nexec sleep 30\n' > "$SLOW_BIN/git"
chmod +x "$SLOW_BIN/git"
write_record "$FX_OUT" s32 "$A32" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A32"
start32="$(date +%s)"
printf '{"session_id":"s32","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"printf harmless"}}' \
  | CLAUDE_PROJECT_DIR="$FX_PROJ" HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" PATH="$SLOW_BIN:$PATH" \
    HIMMEL_HOOK_INTEGRITY_GIT_TIMEOUT_MS=400 \
    node "$LAUNCHER" --optional "$FX_PROJ/$REL" >"$T/last.out" 2>"$T/last.err"
LAST_RC=$?
elapsed32=$(( $(date +%s) - start32 ))
expect_deny "row 32: a git that hangs denies and names the budget it blew" '400 ms verification budget'
if [ "$elapsed32" -le 10 ]; then
  ok "row 32: the deny arrived in ${elapsed32}s, nowhere near the stub's 30 s hang"
else
  bad "row 32: the hung git was not bounded (${elapsed32}s)"
fi
if [ -e "$FX_OUT/s32.json.lock" ]; then
  bad "row 32: the record lock was left held after the timeout"
else
  ok "row 32: the record lock is released after the timeout"
fi

ASIDE_SUFFIX='.old-4242-a1b2c3'

fixture r33
A33="$(fx_commit A c1)"; fx_publish "$A33"; BLOB_A33="$(fx_blob)"
R33="$FX_OUT/s33.json"
write_record "$FX_OUT" s33 "$A33" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A33"
LOCK33="$R33.lock"
mkdir -p "$LOCK33"
printf 'pid=%s\npid_namespace=posix\nstart_time=%s\n' "$$" "$(proc_start $$)" > "$LOCK33/owner"
chmod 600 "$R33"
mv "$R33" "$R33$ASIDE_SUFFIX"
launch "$FX_PROJ" "$FX_OUT" s33 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 33: a reader inside a LIVE publisher's window does not fail open" 'is still in flight'
if [ -f "$R33$ASIDE_SUFFIX" ] && [ ! -f "$R33" ]; then
  ok "row 33: a live publisher's window is waited out, never stolen"
else
  bad "row 33: the reader touched a live publisher's aside"
fi
rm -rf "$LOCK33"

fixture r34
A34="$(fx_commit A c1)"; fx_publish "$A34"
R34="$FX_OUT/s34.json"
write_record "$FX_OUT" s34 - - - "$REL" "$STALE"
LOCK34="$R34.lock"
mkdir -p "$LOCK34"
printf 'pid=%s\npid_namespace=posix\nstart_time=%s\n' "$$" "$(proc_start $$)" > "$LOCK34/owner"
chmod 600 "$R34"
mv "$R34" "$R34$ASIDE_SUFFIX"
R34_SRC="$R34$ASIDE_SUFFIX" R34_DST="$R34" R34_LOCK="$LOCK34" \
  bash -c 'sleep 0.05; mv -f "$R34_SRC" "$R34_DST"; rm -rf "$R34_LOCK"' &
PUB34=$!
launch "$FX_PROJ" "$FX_OUT" s34 "$LAUNCHER" --optional "$FX_PROJ/$REL"
wait "$PUB34" 2>/dev/null
expect_deny "row 34: the reader waits the window out and verifies against the record that lands"
if grep -q 'in flight' "$T/last.err"; then
  bad "row 34: the deny came from the in-flight branch, not from the landed record: $(cat "$T/last.err")"
else
  ok "row 34: the deny is the landed record's verdict, not the in-flight refusal"
fi
rm -rf "$LOCK34"

fixture r35
A35="$(fx_commit A c1)"; fx_publish "$A35"
R35="$FX_OUT/s35.json"
write_record "$FX_OUT" s35 - - - "$REL" "$STALE"
INCUMBENT35="$(cat "$R35")"
LOCK35="$R35.lock"
mkdir -p "$LOCK35"
printf 'pid=%s\npid_namespace=posix\nstart_time=\n' "$(dead_pid)" > "$LOCK35/owner"
chmod 600 "$R35"
mv "$R35" "$R35$ASIDE_SUFFIX"
launch "$FX_PROJ" "$FX_OUT" s35 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 35: a publisher killed mid-window does not leave verification silently off"
if [ -f "$R35" ] && [ "$(cat "$R35")" = "$INCUMBENT35" ]; then
  ok "row 35: the incumbent record is put back, so the deny is not a wedge either"
else
  bad "row 35: the incumbent was not restored — the session stays without a record"
fi
if [ -e "$LOCK35" ]; then
  bad "row 35: the dead publisher's lock is still held"
else
  ok "row 35: the dead publisher's stale lock was reclaimed on the way through"
fi

fixture r36
guard_write "$FX_PROJ/$REL" A
LOCK36="$FX_OUT/s36.json.lock"
mkdir -p "$LOCK36"
printf 'pid=%s\npid_namespace=posix\nstart_time=%s\n' "$$" "$(proc_start $$)" > "$LOCK36/owner"
launch "$FX_PROJ" "$FX_OUT" s36 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 36: a held lock with no aside (the recorder's first record) still fails open"
rm -rf "$LOCK36"

R37D="$T/r37"
mkdir -p "$R37D"
cat > "$R37D/drive.js" <<'DRV37'
const fs = require('node:fs');
const path = require('node:path');
const mod = require(process.argv[2]);
const recordPath = process.argv[3];
const aside = process.argv[4];
const trigger = process.argv[5];
const scriptPath = process.argv[6];
const sessionId = process.argv[7];
const lockDir = `${recordPath}.lock`;

let finished = false;
const finish = (dropLock) => {
  if (finished) return;
  finished = true;
  fs.renameSync(aside, recordPath);          // the publish lands
  if (dropLock) fs.rmSync(lockDir, { recursive: true, force: true });
};

const realExists = fs.existsSync;
const realReaddir = fs.readdirSync;
if (trigger === 'lock') {
  // The publisher is entirely done by the time the reader looks for the lock.
  fs.existsSync = (p) => {
    if (String(p) === lockDir) finish(true);
    return realExists(p);
  };
} else {
  // persistIntegrityRecord unlinks the aside before its caller releases the
  // lock, so the aside can be gone while the lock is still held.
  fs.readdirSync = (p, ...rest) => {
    if (String(p) === path.dirname(recordPath)) finish(false);
    return realReaddir(p, ...rest);
  };
}
let result;
try {
  result = mod.verifyProjectHookIntegrity(scriptPath, sessionId);
} finally {
  fs.existsSync = realExists;
  fs.readdirSync = realReaddir;
}
console.log(JSON.stringify({
  finished,
  ok: result.ok === true,
  reason: result.reason || '',
  recordBack: realExists(recordPath),
}));
DRV37

drive_r37() {
  fixture "r37$2"
  fx_commit A c1 >/dev/null; fx_publish HEAD
  write_record "$FX_OUT" "$1" - - - "$REL" "$STALE"
  local rec="$FX_OUT/$1.json"
  mkdir -p "$rec.lock"
  printf 'pid=%s\npid_namespace=posix\nstart_time=%s\n' "$$" "$(proc_start $$)" > "$rec.lock/owner"
  chmod 600 "$rec"
  mv "$rec" "$rec$ASIDE_SUFFIX"
  local out
  out="$(CLAUDE_PROJECT_DIR="$FX_PROJ" HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" \
    node "$R37D/drive.js" "$HOOKS_DIR/hook-integrity.js" "$rec" "$rec$ASIDE_SUFFIX" "$2" \
      "$FX_PROJ/$REL" "$1")"
  if [ "$(printf '%s' "$out" | jq -r '.finished')" != "true" ] \
    || [ "$(printf '%s' "$out" | jq -r '.recordBack')" != "true" ]; then
    bad "$3 — the staged publisher never completed, so the row proved nothing: $out"
    return
  fi
  if [ "$(printf '%s' "$out" | jq -r '.ok')" = "false" ]; then
    ok "$3"
  else
    bad "$3 — the reader failed open past a record that was on disk: $out"
  fi
  if [ "$(printf '%s' "$out" | jq -r '.ok')" = "false" ] \
    && [ "$(printf '%s' "$out" | jq -r '.reason')" = "" ]; then
    ok "$3 (the verdict is the restored record's, not an in-flight refusal)"
  else
    bad "$3 — expected the record's own deny, got: $out"
  fi
  rm -rf "$rec.lock"
}
drive_r37 s37a lock  "row 37a: a lock that vanished because the publish LANDED re-reads before failing open"
drive_r37 s37b aside "row 37b: an aside that vanished because the publish LANDED re-reads before failing open"

fixture r38
fx_commit A c1 >/dev/null; fx_publish HEAD
R38="$FX_OUT/s38.json"
write_record "$FX_OUT" s38 - - - "$REL" "$STALE"
LOCK38="$R38.lock"
mkdir -p "$LOCK38"
printf 'pid=%s\npid_namespace=posix\nstart_time=%s\n' "$$" "$(proc_start $$)" > "$LOCK38/owner"
chmod 600 "$R38"
mv "$R38" "$R38$ASIDE_SUFFIX"
printf 'an aside an earlier window never cleaned up\n' > "$R38.old-1111-c0ffee"
launch "$FX_PROJ" "$FX_OUT" s38 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 38: a leftover second aside makes the window ambiguous, and ambiguous denies" \
  'more than one unresolved publication aside'
if [ "$LAST_RC" -eq 2 ] && [ -f "$R38$ASIDE_SUFFIX" ] \
  && [ -f "$R38.old-1111-c0ffee" ] && [ ! -f "$R38" ]; then
  ok "row 38: neither aside is guessed at — the reader refuses instead of restoring one"
else
  bad "row 38: the reader picked an incumbent out of an ambiguous window"
fi
rm -rf "$LOCK38"

R39D="$T/r39"
mkdir -p "$R39D"
cat > "$R39D/drive.js" <<'DRV39'
const fs = require('node:fs');
const path = require('node:path');
const mod = require(process.argv[2]);
const recordPath = process.argv[3];

const mine = mod.acquireRecordLock(recordPath);
// The residual state, built with the real operations in the real order: a
// reclaimer renames our live lock aside, then a successor mkdirs the vacated
// path and stamps its OWN owner file.
fs.renameSync(mine, `${mine}.dead.stolen`);
fs.mkdirSync(mine);
fs.writeFileSync(path.join(mine, 'owner'), 'pid=1\npid_namespace=posix\nstart_time=\n');
const successor = fs.readFileSync(path.join(mine, 'owner'), 'utf8');
mod.releaseRecordLock(mine);   // our critical section ends; we release what we think we hold
const survived = fs.existsSync(mine)
  && fs.readFileSync(path.join(mine, 'owner'), 'utf8') === successor;

// Control: "never release" would pass the assertion above and wedge every
// future acquire, so a lock we DO own must still come down.
fs.rmSync(mine, { recursive: true, force: true });
const own = mod.acquireRecordLock(recordPath);
if (own) mod.releaseRecordLock(own);
console.log(JSON.stringify({
  acquired: mine !== null,
  survived,
  released: own !== null && !fs.existsSync(mine),
}));
DRV39
OUT39="$(node "$R39D/drive.js" "$HOOKS_DIR/hook-integrity.js" "$R39D/rec.json")"
if [ "$(printf '%s' "$OUT39" | jq -r '.acquired')" != "true" ]; then
  bad "row 39: the driver never took a lock, so the row proved nothing: $OUT39"
elif [ "$(printf '%s' "$OUT39" | jq -r '.survived')" = "true" ]; then
  ok "row 39: releasing a lock a successor now owns is a no-op, not a deletion"
else
  bad "row 39: the release deleted the successor's live lock: $OUT39"
fi
if [ "$(printf '%s' "$OUT39" | jq -r '.released')" = "true" ]; then
  ok "row 39: a lock this process really owns is still released"
else
  bad "row 39: release refused a lock we own — the next acquire is wedged: $OUT39"
fi

fixture lib-closure
mkdir -p "$FX_PROJ/scripts/hooks/lib" "$FX_PROJ/scripts/guardrails" "$FX_PROJ/scripts/lib"
cat > "$FX_PROJ/$REL" <<'LIBG_EOF'
#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/lib/helper.sh"
if ! { [ -r "$(dirname "${BASH_SOURCE[0]}")/../guardrails/lib.sh" ] && . "$(dirname "${BASH_SOURCE[0]}")/../guardrails/lib.sh"; } 2>/dev/null; then exit 2; fi
_armor="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/armor.sh"
. "$_armor"
exit 0
LIBG_EOF
# shellcheck disable=SC2016 # literal shell/JS text for the fixture, expanded by its reader
printf '#!/usr/bin/env bash\n. "${BASH_SOURCE[0]%%/*}/nested.sh"\n' > "$FX_PROJ/scripts/hooks/lib/helper.sh"
for lib in scripts/hooks/lib/nested.sh scripts/guardrails/lib.sh scripts/lib/armor.sh; do
  printf '#!/usr/bin/env bash\n: lib\n' > "$FX_PROJ/$lib"
done
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m libs
fx_publish HEAD
printf '{"session_id":"lib-s1","hook_event_name":"SessionStart"}' \
  | CLAUDE_PROJECT_DIR="$FX_PROJ" HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" bash "$RECORDER" >/dev/null 2>&1
LIB_REC="$FX_OUT/lib-s1.json"
if [ -n "$(record_pin "$LIB_REC" scripts/lib/armor.sh)" ] && [ -n "$(jq -r '.anchor_ref // ""' "$LIB_REC")" ]; then
  ok "row 40: the recorder pins scripts/lib/*.sh too (a v2 record with the lib pin)"
else
  bad "row 40: no v2 record with a scripts/lib pin: $(cat "$LIB_REC" 2>/dev/null)"
fi

launch "$FX_PROJ" "$FX_OUT" lib-s1 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 41: a member whose whole sourced closure matches its pins runs"

for lib in scripts/hooks/lib/nested.sh scripts/guardrails/lib.sh scripts/lib/armor.sh scripts/hooks/lib/helper.sh; do
  cp "$FX_PROJ/$lib" "$T/lib.orig"
  printf '# tampered\n' >> "$FX_PROJ/$lib"
  launch "$FX_PROJ" "$FX_OUT" lib-s1 "$LAUNCHER" --optional "$FX_PROJ/$REL"
  expect_deny "row 42: an edited sourced lib ($lib) denies the member that sources it" "$lib"
  cp "$T/lib.orig" "$FX_PROJ/$lib"
done
launch "$FX_PROJ" "$FX_OUT" lib-s1 "$LAUNCHER" --chain "$FX_PROJ/$REL"
expect_allow "row 42 control: restored libs run again (the denies above were the edits)"

printf '# advanced\n' >> "$FX_PROJ/scripts/lib/armor.sh"
git -C "$FX_PROJ" commit -q -am 'advance armor'
fx_publish HEAD
launch "$FX_PROJ" "$FX_OUT" lib-s1 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 43: a lib advanced to the anchor tip re-pins instead of denying"
expect_pin "$LIB_REC" scripts/lib/armor.sh "$(fx_blob scripts/lib/armor.sh)" "row 43: the lib's pin advanced to the tip blob"

# shellcheck disable=SC2016 # literal shell/JS text for the fixture, expanded by its reader
printf '. "$(dirname "${BASH_SOURCE[0]}")/late.sh"\n' >> "$FX_PROJ/scripts/hooks/lib/helper.sh"
git -C "$FX_PROJ" commit -q -am 'helper sources late.sh'
fx_publish HEAD
printf '#!/usr/bin/env bash\n: late\n' > "$FX_PROJ/scripts/hooks/lib/late.sh"
launch "$FX_PROJ" "$FX_OUT" lib-s1 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 44: a sourced lib with no session pin denies" "scripts/hooks/lib/late.sh"
rm -f "$FX_PROJ/scripts/hooks/lib/late.sh"
launch "$FX_PROJ" "$FX_OUT" lib-s1 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 44: a sourced lib that is absent everywhere the walk looks denies too" "unresolved"
git -C "$FX_PROJ" revert --no-edit HEAD >/dev/null
fx_publish HEAD
launch "$FX_PROJ" "$FX_OUT" lib-s1 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 44 control: with the late.sh source line reverted (and re-pinned to the tip) the member runs"

REL_U='scripts/hooks/unresolved.sh'
# shellcheck disable=SC2016 # literal shell/JS text for the fixture, expanded by its reader
printf '#!/usr/bin/env bash\n. "$SOME_LIB_FROM_NOWHERE"\nexit 0\n' > "$FX_PROJ/$REL_U"
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m unresolved
fx_publish HEAD
printf '{"session_id":"lib-s2","hook_event_name":"SessionStart"}' \
  | CLAUDE_PROJECT_DIR="$FX_PROJ" HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" bash "$RECORDER" >/dev/null 2>&1
launch "$FX_PROJ" "$FX_OUT" lib-s2 "$LAUNCHER" --optional "$FX_PROJ/$REL_U"
expect_deny "row 45: a source statement that resolves to no file denies" "unresolved"

REL_N='scripts/hooks/nonsh.sh'
printf 'exit 0\n' > "$FX_PROJ/scripts/lib/payload"
printf '#!/usr/bin/env bash\n. scripts/lib/payload\nexit 0\n' > "$FX_PROJ/$REL_N"
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m nonsh
fx_publish HEAD
printf '{"session_id":"lib-s3","hook_event_name":"SessionStart"}' \
  | CLAUDE_PROJECT_DIR="$FX_PROJ" HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" bash "$RECORDER" >/dev/null 2>&1
launch "$FX_PROJ" "$FX_OUT" lib-s3 "$LAUNCHER" --optional "$FX_PROJ/$REL_N"
expect_deny "row 45b: a literal source of an unpinnable non-.sh file denies" "unresolved"

LIB2_REC="$FX_OUT/lib-s2.json"
unpin_armor() {
  jq 'del(.pins["scripts/lib/armor.sh"])' "$LIB2_REC" >"$T/lib-s2.json" &&
    chmod 600 "$LIB2_REC" && cp "$T/lib-s2.json" "$LIB2_REC"
  if [ -n "$(record_pin "$LIB2_REC" scripts/lib/armor.sh)" ]; then
    bad "row 47 setup: the armor.sh pin is still in the record"
  fi
}
unpin_armor
launch "$FX_PROJ" "$FX_OUT" lib-s2 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 47: an unpinned lib at the anchor tip's bytes is adopted"
expect_pin "$LIB2_REC" scripts/lib/armor.sh "$(fx_blob scripts/lib/armor.sh)" "row 47: the adopted lib's pin was persisted"
unpin_armor
printf '# off-tip\n' >> "$FX_PROJ/scripts/lib/armor.sh"
launch "$FX_PROJ" "$FX_OUT" lib-s2 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 47: an unpinned lib whose bytes are on no anchor-line commit denies" "anchor line"
git -C "$FX_PROJ" checkout -q -- scripts/lib/armor.sh

unpin_armor
OLD_ARMOR="$(fx_blob scripts/lib/armor.sh)"
printf '# main moved\n' >> "$FX_PROJ/scripts/lib/armor.sh"
git -C "$FX_PROJ" commit -q -am 'main moves armor'
MOVED="$(git -C "$FX_PROJ" rev-parse HEAD)"
fx_publish HEAD
git -C "$FX_PROJ" reset -q --hard HEAD~1
launch "$FX_PROJ" "$FX_OUT" lib-s2 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 48: an unpinned lib behind a moved anchor tip, on the anchor line, is adopted"
expect_pin "$LIB2_REC" scripts/lib/armor.sh "$OLD_ARMOR" "row 48: the adopted lib's pin is its own on-disk blob"
git -C "$FX_PROJ" reset -q --hard "$MOVED"

# shellcheck disable=SC2016 # literal shell/JS text for the fixture, expanded by its reader
node -e '
const m = require(process.argv[1]);
const fs = require("fs"); const path = require("path");
const root = process.argv[2];
const members = new Set();
for (const f of [".claude/settings.json", "marketplace/plugins/himmel-ops/hooks/hooks.json"]) {
  for (const x of fs.readFileSync(path.join(root, f), "utf8").matchAll(/scripts\/hooks\/[A-Za-z0-9_.-]+\.sh/g)) members.add(x[0]);
}
const bad = [];
const seen = new Set();
const queue = [...members];
while (queue.length) {
  const rel = queue.shift();
  if (seen.has(rel)) continue;
  seen.add(rel);
  const r = m.sourcedClosure(path.join(root, rel), root);
  for (const u of r.unresolved) bad.push(`${rel}: unresolved ${u}`);
  for (const lib of r.libs) {
    const k = path.relative(root, lib);
    if (!m.PIN_DIRS.some((d) => k.startsWith(`${d}/`))) bad.push(`${rel}: ${k} is outside the pinned dirs`);
    else queue.push(k);
  }
}
console.log(bad.length ? bad.join("\n") : `ok ${members.size} members, ${seen.size} files`);
' "$HOOKS_DIR/hook-integrity.js" "$REPO_ROOT" >"$T/closure.out" 2>&1
if grep -q '^ok [0-9]' "$T/closure.out"; then
  ok "row 46: every dispatched member's sourced closure resolves under the pinned dirs ($(cat "$T/closure.out"))"
else
  bad "row 46: dispatched closure gaps: $(cat "$T/closure.out")"
fi

unset HIMMEL_UPDATE_CHANNEL
chan_fixture() {
  fixture "$1"
  CA="$(fx_commit A c1)"; BLOB_CA="$(fx_blob)"
  CB="$(fx_commit B c2)"; BLOB_CB="$(fx_blob)"
  CC="$(fx_commit C c3)"; fx_publish "$CC"; BLOB_CC="$(fx_blob)"
  guard_write "$FX_PROJ/$REL" B
}
chan_tag() {
  git -C "$FX_PROJ" tag "$1" "$2"
  git -C "$FX_PROJ" push -q origin "refs/tags/$1"
}

chan_fixture r65
chan_tag v1.0.0 "$CB"
write_record "$FX_OUT" s65 "$CA" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_CC"
HIMMEL_UPDATE_CHANNEL=stable launch "$FX_PROJ" "$FX_OUT" s65 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 65: a stable-channel release tag whose bytes are on disk re-pins"
expect_pin "$FX_OUT/s65.json" "$REL" "$BLOB_CB" "row 65: the pin moved to the tag's blob"
expect_anchor "$FX_OUT/s65.json" "$CC" "row 65: the anchor advanced to the tip, as for any re-pin"

chan_fixture r66
chan_tag v1.0.0 "$CA"
write_record "$FX_OUT" s66 "$CA" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_CC"
git -C "$FX_PROJ" tag v9.9.9 "$CB"
HIMMEL_UPDATE_CHANNEL=stable launch "$FX_PROJ" "$FX_OUT" s66 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 66: bytes of a local-only higher tag are denied" "$OLDER"

chan_fixture r67
chan_tag v1.0.0-pre.1 "$CB"
write_record "$FX_OUT" s67 "$CA" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_CC"
HIMMEL_UPDATE_CHANNEL=stable launch "$FX_PROJ" "$FX_OUT" s67 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 67: a -pre tag is off the stable channel and is denied" "$OLDER"
HIMMEL_UPDATE_CHANNEL=pre launch "$FX_PROJ" "$FX_OUT" s67 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 67: the same -pre tag re-pins on the pre channel"

chan_fixture r68
chan_tag v1.0.0 "$CB"
write_record "$FX_OUT" s68 "$CA" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_CC"
mkdir -p "$FX/empty-cache"
HIMMELCTL_CACHE_DIR="$FX/empty-cache" launch "$FX_PROJ" "$FX_OUT" s68 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 68: no channel configured, a release tag does not re-pin" "$OLDER"

chan_fixture r69
chan_tag v1.0.0 "$CB"
mkdir -p "$FX/cache"; printf '{"channel":"stable"}\n' > "$FX/cache/install-profile.json"
write_record "$FX_OUT" s69 "$CA" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_CC"
HIMMELCTL_CACHE_DIR="$FX/cache" launch "$FX_PROJ" "$FX_OUT" s69 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "row 69: the channel read from the install profile re-pins"

chan_fixture r70
chan_tag v1.0.0 "$CB"
chan_tag v2.0.0 "$CC"
write_record "$FX_OUT" s70 "$CA" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_CC"
HIMMEL_UPDATE_CHANNEL=stable launch "$FX_PROJ" "$FX_OUT" s70 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_deny "row 70: only the channel's highest release re-pins; an older tag's bytes are denied" "$OLDER"

chan_fixture h29
chan_tag v1.0.0 "$CA"
chan_tag v1.5.0 "$CB"
chan_tag v2.0.0 "$CC"
if [ "$(git -C "$FX_PROJ" ls-remote origin refs/tags/v1.5.0 | cut -f1)" = "$CB" ] \
  && [ "$(git -C "$FX_PROJ" ls-remote origin refs/tags/v2.0.0 | cut -f1)" = "$CC" ]; then
  ok "R13149-29 control: the middle release tag is published at B, the highest at C"
else
  bad "R13149-29 control: origin lacks v1.5.0 at B or v2.0.0 at C"
fi
write_record "$FX_OUT" h29 "$CA" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_CA"
HIMMEL_UPDATE_CHANNEL=stable launch "$FX_PROJ" "$FX_OUT" h29 "$LAUNCHER" --optional "$FX_PROJ/$REL"
expect_allow "R13149-29: a non-highest release's bytes above the pin are allowed by the walk (I1 residual)"
expect_pin "$FX_OUT/h29.json" "$REL" "$BLOB_CB" "R13149-29: the pin moved to B"

SC="$T/sc"
mkdir -p "$SC/scripts/hooks" "$SC/scripts/lib"
printf '#!/usr/bin/env bash\n: lib\n' > "$SC/scripts/lib/armor.sh"
sc_case() {
  cat > "$SC/scripts/hooks/m.sh"
  local got
  got="$(node -e '
const m = require(process.argv[1]);
const r = m.sourcedClosure(process.argv[2] + "/scripts/hooks/m.sh", process.argv[2]);
console.log(r.libs.length + " " + r.unresolved.length);
' "$HOOKS_DIR/hook-integrity.js" "$SC" 2>&1)"
  if [ "$got" = "$2 $3" ]; then ok "$1"; else bad "$1: want libs/unresolved '$2 $3', got '$got'"; fi
}
# shellcheck disable=SC2016 # literal shell text for the fixtures, expanded by their reader
{
sc_case "row 49: a source inside a single-quoted string still denies (scanned as code, as on main)" 0 1 <<'E'
echo 'if source "$MISSING"'
E
sc_case "row 49: a source inside a double-quoted string still denies" 0 1 <<'E'
echo "then source $MISSING_LIB"
E
sc_case "row 49: a source inside a quoted heredoc body still denies (both lines)" 0 2 <<'E'
cat <<'EOT'
source "$MISSING"
. "$ALSO_MISSING"
EOT
E
sc_case "row 49: a source in plain text of an unquoted heredoc body still denies" 0 1 <<'E'
cat <<-EOT
	source "$MISSING"
	EOT
E
sc_case "row 49 control: a real command-position source of an unresolvable ref denies" 0 1 <<'E'
source "$MISSING"
E
sc_case "row 49 control: a source after a heredoc ends is a real statement" 0 1 <<'E'
cat <<'EOT'
text
EOT
source "$MISSING"
E
sc_case "row 49 control: a source inside a command substitution in a double-quoted string denies" 0 1 <<'E'
x="$(. "$MISSING")"
E
sc_case "row 49 control: a source inside a command substitution in an unquoted heredoc body denies" 0 1 <<'E'
cat <<EOT
$(. "$MISSING")
EOT
E
sc_case "row 49 control: an unterminated quote scans as before and denies" 0 1 <<'E'
echo 'oops
source "$MISSING"
E
sc_case "row 50: a command-substitution prefix that is not a self-dir form denies" 0 1 <<'E'
source "$(printf /outside)/scripts/lib/armor.sh"
E
sc_case "row 50: a ref neither assigned in-file nor a known self-dir form denies" 0 1 <<'E'
source "$NOWHERE_REF/scripts/lib/armor.sh"
E
sc_case "row 50: a ref assigned a non-self-dir command substitution denies" 0 1 <<'E'
X="$(printf /outside)"
source "$X/scripts/lib/armor.sh"
E
sc_case "row 50: an assigned ref resolves only through its assignment (no file-dir or root fallback)" 0 1 <<'E'
X="$(dirname "$0")/nowhere"
source "$X/scripts/lib/armor.sh"
E
sc_case "row 50 control: a ref assigned a self-dir form resolves" 1 0 <<'E'
D="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$D/../lib/armor.sh"
E
sc_case "row 50 control: a dirname-of-zero prefix resolves" 1 0 <<'E'
source "$(dirname "$0")/../lib/armor.sh"
E
sc_case "row 50 control: CLAUDE_PROJECT_DIR resolves" 1 0 <<'E'
source "${CLAUDE_PROJECT_DIR}/scripts/lib/armor.sh"
E
sc_case "row 51: comment-looking lines inside a quoted string do not hide a later real source" 0 1 <<'E'
echo 'x
# '
source "$MISSING"
echo 'y
# '
E
sc_case "row 52: a self-dir subst over a ref assigned an absolute path denies (cd resolves outside the checkout)" 0 1 <<'E'
X=/outside; source "$(cd $X && pwd)/scripts/lib/armor.sh"
E
sc_case "row 52 control: a self-dir subst over a ref assigned a self-dir form resolves" 1 0 <<'E'
X="$(dirname "$0")"; source "$(cd "$X" && pwd)/../lib/armor.sh"
E
sc_case "row 53: a parameter-expansion operator on CLAUDE_PROJECT_DIR is not the plain value" 0 1 <<'E'
source "${CLAUDE_PROJECT_DIR:+/outside}/scripts/lib/armor.sh"
E
sc_case "row 53: a parameter-expansion operator on BASH_SOURCE inside a self-dir subst denies" 0 1 <<'E'
source "$(dirname ${BASH_SOURCE:+/outside})/../lib/armor.sh"
E
sc_case "row 53 control: an empty-default CLAUDE_PROJECT_DIR resolves" 1 0 <<'E'
source "${CLAUDE_PROJECT_DIR:-}/scripts/lib/armor.sh"
E
sc_case "row 53 control: a source inside bash -c quotes still joins the closure (the any-position pass reads quoted text on purpose)" 1 0 <<'E'
bash -c '. ../lib/armor.sh'
E
sc_case "row 54: a self-dir subst whose cd target is a literal absolute path denies" 0 1 <<'E'
source "$(cd / && pwd)/scripts/lib/armor.sh"
E
sc_case "row 54: a self-dir subst whose cd target is a cwd-relative path denies" 0 1 <<'E'
source "$(cd ../../.. && pwd)/scripts/lib/armor.sh"
E
sc_case "row 54: a suffix strip on CLAUDE_PROJECT_DIR names its parent, not the checkout" 0 1 <<'E'
source "${CLAUDE_PROJECT_DIR%/*}/scripts/lib/armor.sh"
E
sc_case "row 54 control: BASH_SOURCE suffix strip is the file's own dirname" 1 0 <<'E'
source "${BASH_SOURCE[0]%/*}/../lib/armor.sh"
E
sc_case "row 55: a dirname subst with no self reference denies" 0 1 <<'E'
source "$(dirname /)/scripts/lib/armor.sh"
E
sc_case "row 55: a bare cd subst with no self reference denies" 0 1 <<'E'
source "$(cd && pwd)/scripts/lib/armor.sh"
E
sc_case "row 55 control: a nested-quote dirname of $0 resolves" 1 0 <<'E'
source "$(cd "$(dirname "$0")" && pwd)/../lib/armor.sh"
E
sc_case "row 56: an apostrophe in a comment after a case-arm paren does not hide a later real source" 0 1 <<'E'
case $x in
x)# don't
source "$MISSING" ;;
y)# won't
esac
E
sc_case "row 56: the same with a command-substitution operand outside the checkout" 0 1 <<'E'
case $x in
x)# don't
source "$(printf /outside)/scripts/lib/armor.sh" ;;
y)# won't
esac
E
sc_case "row 56: a comment after a redirection operator is a comment" 0 1 <<'E'
true >/dev/null <# don't
source "$MISSING"
true >/dev/null <# won't
E
sc_case "row 57: a left shift inside (( )) does not hide a later real source" 0 1 <<'E'
(( n = 1 << b ))
source "$MISSING"
b
E
sc_case "row 57: a left shift inside an arithmetic substitution does not hide a later real source" 0 1 <<'E'
x=$(( 1 << b ))
source "$MISSING"
b
E
sc_case "row 58: eval of a double-quoted string runs its source" 0 1 <<'E'
eval "true; source \"$MISSING\""
E
sc_case "row 58: bash -c of a single-quoted string runs its source" 0 1 <<'E'
bash -c 'true; source "$MISSING"'
E
sc_case "row 58: sh -lc of a double-quoted string runs its source" 0 1 <<'E'
sh -lc "true; source $MISSING"
E
sc_case "row 58: a path-qualified shell -c runs its source" 0 1 <<'E'
/bin/bash -c 'true; source "$MISSING"'
E
sc_case "row 58: a flag cluster after c still runs its source" 0 1 <<'E'
bash -cl 'true; source "$MISSING"'
E
sc_case "row 58: eval after -- runs its source" 0 1 <<'E'
eval -- 'true; source "$MISSING"'
E
sc_case "row 62: a shell option with an argument before -c runs its source" 0 1 <<'E'
bash -o pipefail -c 'true; source "$MISSING"'
E
sc_case "row 62: bash -O extglob -c runs its source" 0 1 <<'E'
bash -O extglob -c 'true; source "$MISSING"'
E
sc_case "row 62: a line continuation before the string still runs its source" 0 1 <<'E'
bash -c \
  'true; source "$MISSING"'
E
sc_case "row 62: a quoted \$BASH -c runs its source" 0 1 <<'E'
"$BASH" -c 'true; source "$MISSING"'
E
sc_case "row 62: mksh -c runs its source" 0 1 <<'E'
mksh -c 'true; source "$MISSING"'
E
sc_case "row 62: a trap string runs its source" 0 1 <<'E'
trap 'true; source "$MISSING"' EXIT
E
sc_case "row 62: a variable later eval-ed runs its source" 0 1 <<'E'
cmd='true; source "$MISSING"'
eval "$cmd"
E
sc_case "row 62: a heredoc fed to bash runs its source" 0 1 <<'E'
bash <<EOT
source "$MISSING"
EOT
E
sc_case "row 62: echo piped into bash runs its source" 0 1 <<'E'
echo 'true; source "$MISSING"' | bash
E
sc_case "row 62: a plain assignment of source text still denies (cannot prove it is never run)" 0 1 <<'E'
msg='true; source "$MISSING"'
echo "$msg"
E
sc_case "row 62: cat of a heredoc into a file still denies" 0 1 <<'E'
cat > out.txt <<EOT
true; source "$MISSING"
EOT
E
sc_case "row 58: echo of the same string still denies" 0 1 <<'E'
echo "true; source \"$MISSING\""
E
sc_case "row 59: a heredoc with a double-quoted delimiter still denies" 0 1 <<'E'
cat <<"EOT"
source "$MISSING"
EOT
E
sc_case "row 59: a heredoc with a backslash delimiter still denies" 0 1 <<'E'
cat <<\EOT
source "$MISSING"
EOT
E
sc_case "row 60: a source in a backtick span inside double quotes runs" 0 1 <<'E'
x="`true; source $MISSING`"
E
sc_case "row 60: a source in a backtick span in an unquoted heredoc body runs" 0 1 <<'E'
cat <<EOT
`true; source $MISSING`
EOT
E
sc_case "row 61 control: a real assignment after a quoted word on the same line is one" 1 0 <<'E'
echo 'x'; D="$(dirname "$0")"
source "$D/../lib/armor.sh"
E
sc_case "row 63 a01: a brace group piped into bash" 0 1 <<'E'
{ echo '
source $X/y.sh'
} | bash
E
sc_case "row 63 a02: a backtick span that echoes the text, then eval" 0 1 <<'E'
x=`:;echo '; source $X/y.sh'`
eval "$x"
E
sc_case "row 63 a03: printf -v into a variable, then eval" 0 1 <<'E'
cmd='; source $X/y.sh'
printf -v run '%s' "$cmd"
eval "$run"
E
sc_case "row 63 a04: echo into a file, then bash the file" 0 1 <<'E'
echo '; source $X/y.sh' > /tmp/zz.sh
bash /tmp/zz.sh
E
sc_case "row 63 a05: cat a heredoc into a file, then bash the file" 0 1 <<'E'
cat > /tmp/zz.sh <<'EOF'
source $X/y.sh
EOF
bash /tmp/zz.sh
E
sc_case "row 63 a06: echo into a bash process substitution on fd 3" 0 1 <<'E'
exec 3> >(bash)
echo '; source $X/y.sh' >&3
E
sc_case "row 63 a07: a colon default assigns the text, then eval" 0 1 <<'E'
: "${x:=; source $X/y.sh}"
eval "$x"
E
sc_case "row 63 a08: a function shadows echo with eval" 0 1 <<'E'
echo() { eval "$*"; }
echo '; source $X/y.sh'
E
sc_case "row 63 a09: PS4 with set -x runs a command substitution" 0 1 <<'E'
PS4='$(source $X/y.sh)'
set -x
:
E
sc_case "row 63 a10: an arithmetic test subscript runs a command substitution" 0 1 <<'E'
x='a[$(source $X/y.sh)]'
[[ "$x" -eq 0 ]]
E
sc_case "row 63 a11: the prompt-expansion operator runs a command substitution" 0 1 <<'E'
x='$(source $X/y.sh)'
echo "${x@P}"
E
sc_case "row 63 a12: an exported variable consumed by another script" 0 1 <<'E'
export CMD='; source $X/y.sh'
bash ./other.sh
E
sc_case "row 63 a13: cat a heredoc into a bash process substitution on fd 3" 0 1 <<'E'
exec 3> >(bash)
cat >&3 <<'EOF'
source $X/y.sh
EOF
E
sc_case "row 63 control: a bare source of the same unresolvable ref denies" 0 1 <<'E'
source $X/y.sh
E
sc_case "row 64: a self-dir cd that climbs out of the checkout denies" 0 1 <<'E'
source "$(cd "$(dirname "$0")/../../.." && pwd)/scripts/lib/armor.sh"
E
sc_case "row 64: a cd - after the self cd denies" 0 1 <<'E'
source "$(cd "$(dirname "$0")" && cd - && pwd)/scripts/lib/armor.sh"
E
sc_case "row 64: a bare cd after the self cd denies" 0 1 <<'E'
source "$(cd "$(dirname "$0")" && cd && pwd)/scripts/lib/armor.sh"
E
sc_case "row 64: a second assignment on a line is recorded (CLAUDE_PROJECT_DIR outside)" 0 1 <<'E'
A=1; CLAUDE_PROJECT_DIR=/outside
source "${CLAUDE_PROJECT_DIR}/scripts/lib/armor.sh"
E
sc_case "row 64 control: a self-dir cd that stays inside the checkout resolves" 1 0 <<'E'
source "$(cd "$(dirname "$0")/../.." && pwd)/scripts/lib/armor.sh"
E
sc_case "row 64 control: a harmless first assignment does not hide a self-dir second one" 1 0 <<'E'
A=1; D="$(dirname "$0")"
source "$D/../lib/armor.sh"
E
sc_case "row 71: a bare-variable source with an environment-chosen assignment reads as unresolved" 1 1 <<'E'
HERE="$(dirname "$0")"
_x="$HERE/../lib/armor.sh"; [ -z "${ENV_LIB:-}" ] || _x="$ENV_LIB"
. "$_x"
E
sc_case "row 71 control: a bare-variable source whose every assignment is a literal path resolves" 1 0 <<'E'
HERE="$(dirname "$0")"
_x="$HERE/../lib/armor.sh"; [ -n "${A:-}" ] && _x="$HERE/../lib/armor.sh"
. "$_x"
E
}

P65="$T/row65"
mkdir -p "$P65/marketplace/plugins/himmel-ops/hooks"
H65="$P65/marketplace/plugins/himmel-ops/hooks/fake-plugin-hook.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$H65"
chmod +x "$H65"
git -C "$P65" init -q
git -C "$P65" -c user.email=t@t -c user.name=t add -A
git -C "$P65" -c user.email=t@t -c user.name=t commit -q -m plugin-hook
OUT65="$T/row65-out"
printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$P65" HIMMEL_HOOK_INTEGRITY_DIR="$OUT65" bash "$RECORDER" >/dev/null
printf '#!/usr/bin/env bash\nexit 0\n# tampered\n' > "$H65"
printf '%s' "$PAYLOAD" | CLAUDE_PROJECT_DIR="$P65" HIMMEL_HOOK_INTEGRITY_DIR="$OUT65" \
  node "$LAUNCHER" --optional "$H65" >"$T/row65.out" 2>"$T/row65.err"
rc65=$?
if [ "$rc65" -eq 2 ] && grep -qi 'DENY' "$T/row65.err"; then
  ok "row 65: an edited marketplace/plugins/himmel-ops/hooks file is denied at the launcher"
else
  bad "row 65: expected rc=2 with a DENY message, got rc=$rc65 err=$(cat "$T/row65.err")"
fi

P66="$T/row66"
mkdir -p "$P66/scripts/hooks" "$P66/marketplace/plugins/himmel-ops/hooks/lib"
P66_SETUP=1
cp "$REPO_ROOT/marketplace/plugins/himmel-ops/hooks/lib/hook-jq.sh" "$P66/marketplace/plugins/himmel-ops/hooks/lib/hook-jq.sh" || P66_SETUP=0
cp "$HOOKS_DIR/redirect-webfetch-walled-hosts.sh" "$P66/scripts/hooks/redirect-webfetch-walled-hosts.sh" || P66_SETUP=0
cp "$REPO_ROOT/marketplace/plugins/himmel-ops/hooks/redirect-webfetch-walled-hosts.sh" "$P66/marketplace/plugins/himmel-ops/hooks/redirect-webfetch-walled-hosts.sh" || P66_SETUP=0
git -C "$P66" init -q
git -C "$P66" -c user.email=t@t -c user.name=t add -A
git -C "$P66" -c user.email=t@t -c user.name=t commit -q -m shim
OUT66="$T/row66-out"
PAYLOAD66='{"session_id":"worker-session-66","hook_event_name":"PreToolUse","tool_name":"WebFetch","tool_input":{"url":"https://example.com/","prompt":"p"}}'
printf '%s' "$PAYLOAD66" | CLAUDE_PROJECT_DIR="$P66" HIMMEL_HOOK_INTEGRITY_DIR="$OUT66" bash "$RECORDER" >/dev/null
printf '%s' "$PAYLOAD66" | CLAUDE_PROJECT_DIR="$P66" HIMMEL_HOOK_INTEGRITY_DIR="$OUT66" \
  node "$LAUNCHER" --optional "$P66/scripts/hooks/redirect-webfetch-walled-hosts.sh" >"$T/row66-pre.out" 2>"$T/row66-pre.err"
rc66pre=$?
printf '# tampered\n' >> "$P66/marketplace/plugins/himmel-ops/hooks/redirect-webfetch-walled-hosts.sh"
printf '%s' "$PAYLOAD66" | CLAUDE_PROJECT_DIR="$P66" HIMMEL_HOOK_INTEGRITY_DIR="$OUT66" \
  node "$LAUNCHER" --optional "$P66/scripts/hooks/redirect-webfetch-walled-hosts.sh" >"$T/row66.out" 2>"$T/row66.err"
rc66=$?
if [ "$P66_SETUP" -ne 1 ] || [ "$rc66pre" -ne 0 ]; then
  bad "row 66: setup failed (copies ok=$P66_SETUP) or the untampered pinned shim did not launch, rc=$rc66pre err=$(cat "$T/row66-pre.err")"
elif [ "$rc66" -eq 2 ] && grep -qi 'DENY' "$T/row66.err"; then
  ok "row 66: launching the pinned walled-host shim after its plugin source was edited is denied"
else
  bad "row 66: expected rc=2 with a DENY message, got rc=$rc66 err=$(cat "$T/row66.err")"
fi

LIB_BASE=4ad9069832402eb0a319de44e2674b0edecf5dcd
MAP_REL='scripts/hooks/lib/harness-tool-map.json'
XLATE_REL='scripts/hooks/lib/harness-tool-translate.js'
PROBE_DIR="$T/probe"
LOAD_LOG="$T/load.log"
cat > "$T/load-tracer.js" <<'TRACER_EOF'
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const Module = require('node:module');
const realRequire = Module.prototype.require;
Module.prototype.require = function tracedRequire(request) {
  let resolved = '';
  try { resolved = Module._resolveFilename(request, this); } catch (_e) { resolved = ''; }
  if (path.basename(resolved) === 'harness-tool-translate.js') fs.appendFileSync(process.env.LOAD_LOG, `${resolved}\n`);
  return realRequire.apply(this, arguments);
};
TRACER_EOF

lib_files() {
  mkdir -p "$1/scripts/hooks/lib"
  cp "$HOOKS_DIR/run-hook-with-bash.js" "$HOOKS_DIR/hook-integrity.js" "$1/scripts/hooks/"
  cp "$HOOKS_DIR/lib/harness-tool-translate.js" "$HOOKS_DIR/lib/harness-tool-map.json" "$1/scripts/hooks/lib/"
  local p
  for p in probe-a probe-b; do
    # shellcheck disable=SC2016  # the probe script expands these, not this shell
    printf '#!/usr/bin/env bash\ncat > "$PROBE_DIR/$(basename "$0" .sh)"\nexit 0\n' > "$1/scripts/hooks/$p.sh"
    chmod +x "$1/scripts/hooks/$p.sh"
  done
}

lib_payload() {
  printf '{"session_id":"%s","hook_event_name":"PreToolUse","tool_name":"%s","tool_input":{"command":"printf harmless"}}' "$1" "$2"
}

lib_record() {
  lib_payload "$2" Bash | CLAUDE_PROJECT_DIR="$1" HIMMEL_HOOK_INTEGRITY_DIR="$1.out" bash "$RECORDER" >/dev/null 2>&1
}

mk_lib_project() {
  lib_files "$1"
  git -C "$1" init -q
  git -C "$1" -c user.email=t@t -c user.name=t add -A
  git -C "$1" -c user.email=t@t -c user.name=t commit -q -m libs
  lib_record "$1" "$2"
}

drop_map_entry() {
  local f="$1/$MAP_REL"
  jq 'del(.tools.run_terminal_command)' "$f" > "$f.new" && mv "$f.new" "$f"
}

run_lib() {
  local cwd="$1" proj="$2" rec="$3" runner="$4" payload="$5"
  shift 5
  rm -rf "$PROBE_DIR" "$LOAD_LOG"
  mkdir -p "$PROBE_DIR"
  (cd "$cwd" && printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$proj" HIMMEL_HOOK_INTEGRITY_DIR="$rec" \
    PROBE_DIR="$PROBE_DIR" LOAD_LOG="$LOAD_LOG" NODE_OPTIONS="--require $T/load-tracer.js" \
    node "$runner" "$@" >"$T/last.out" 2>"$T/last.err")
  LAST_RC=$?
}

saw() { jq -r '.tool_name // ""' "$PROBE_DIR/${1:-probe-a}" 2>/dev/null; }
loads() { if [ -f "$LOAD_LOG" ]; then wc -l < "$LOAD_LOG" | tr -d ' '; else printf 0; fi; }

expect_saw() {
  if [ "$LAST_RC" -eq 0 ] && [ "$(saw "${3:-probe-a}")" = "$2" ]; then
    ok "$1"
  else
    bad "$1 — expected rc=0 and the guard to see $2, got rc=$LAST_RC saw='$(saw "${3:-probe-a}")' err=$(cat "$T/last.err")"
  fi
}

expect_unloaded_deny() {
  local label="$1" s
  shift
  if [ "$LAST_RC" -ne 2 ] || [ -e "$PROBE_DIR/probe-a" ] || [ -e "$PROBE_DIR/probe-b" ] || [ -e "$LOAD_LOG" ]; then
    bad "$label — expected rc=2, no guard run and no translator load, got rc=$LAST_RC probe=$(ls "$PROBE_DIR") loads=$(loads) err=$(cat "$T/last.err")"
    return
  fi
  for s in "$@"; do
    grep -qF -- "$s" "$T/last.err" || { bad "$label — stderr does not name '$s': $(cat "$T/last.err")"; return; }
  done
  ok "$label"
}

P0P="$T/lib-p0"
mk_lib_project "$P0P" lib-s0
run_lib "$P0P" "$P0P" "$P0P.out" "$P0P/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s0 run_terminal_command)" --optional "$P0P/scripts/hooks/probe-a.sh"
expect_saw "P0: a pinned table translates a Grok call to Bash" Bash
if [ "$(loads)" = "1" ]; then ok "P0: the translator was loaded exactly once"; else bad "P0: expected one translator load, got $(loads)"; fi
cp "$PROBE_DIR/probe-a" "$T/p0-head.payload" 2>/dev/null || : > "$T/p0-head.payload"
P0B="$T/lib-p0-base"
mkdir -p "$P0B/scripts/hooks/lib"
if git -C "$REPO_ROOT" show "$LIB_BASE:scripts/hooks/run-hook-with-bash.js" > "$P0B/scripts/hooks/run-hook-with-bash.js" \
  && git -C "$REPO_ROOT" show "$LIB_BASE:scripts/hooks/hook-integrity.js" > "$P0B/scripts/hooks/hook-integrity.js" \
  && git -C "$REPO_ROOT" show "$LIB_BASE:$XLATE_REL" > "$P0B/$XLATE_REL" \
  && git -C "$REPO_ROOT" show "$LIB_BASE:$MAP_REL" > "$P0B/$MAP_REL"; then
  cp "$P0P/scripts/hooks/probe-a.sh" "$P0B/scripts/hooks/"
  run_lib "$P0B" "$P0B" "$P0B.out" "$P0B/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s0 run_terminal_command)" --optional "$P0B/scripts/hooks/probe-a.sh"
  if [ "$LAST_RC" -eq 0 ] && [ -s "$T/p0-head.payload" ] && cmp -s "$T/p0-head.payload" "$PROBE_DIR/probe-a"; then
    ok "P0: the guard got the same bytes the base runner gives it"
  else
    bad "P0: payload differs from the base runner's, rc=$LAST_RC head=$(cat "$T/p0-head.payload") base=$(cat "$PROBE_DIR/probe-a" 2>/dev/null)"
  fi
else
  bad "P0: could not read the base runner at $LIB_BASE"
fi

P1P="$T/lib-p1"
mk_lib_project "$P1P" lib-s1
drop_map_entry "$P1P"
run_lib "$P1P" "$P1P" "$P1P.out" "$P1P/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s1 run_terminal_command)" --optional "$P1P/scripts/hooks/probe-a.sh"
expect_unloaded_deny "P1: a table edited after recording refuses before any guard or translator load" 'DENY run-hook-with-bash.js' "$MAP_REL"

P1C="$T/lib-p1c"
mk_lib_project "$P1C" lib-s1c
jq '.tools.Bash = {"claude": "Nothing"}' "$P1C/$MAP_REL" > "$P1C/$MAP_REL.new" && mv "$P1C/$MAP_REL.new" "$P1C/$MAP_REL"
run_lib "$P1C" "$P1C" "$P1C.out" "$P1C/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s1c Bash)" --optional "$P1C/scripts/hooks/probe-a.sh"
expect_unloaded_deny "P1c: a table keyed by a Claude name refuses Claude's own Bash call" 'DENY run-hook-with-bash.js'
run_lib "$P0P" "$P0P" "$P0P.out" "$P0P/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s0 Bash)" --optional "$P0P/scripts/hooks/probe-a.sh"
expect_saw "P1c control: the pinned table leaves a Claude Bash call as Bash" Bash

P2P="$T/lib-p2"
mk_lib_project "$P2P" lib-s2
printf 'module.exports = { translateToolCall: (text) => ({ text }) };\n' >> "$P2P/$XLATE_REL"
run_lib "$P2P" "$P2P" "$P2P.out" "$P2P/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s2 run_terminal_command)" --optional "$P2P/scripts/hooks/probe-a.sh"
expect_unloaded_deny "P2: an edited translator refuses before it is loaded" "$XLATE_REL"

run_lib "$P1P" "$P1P" "$P1P.out" "$P1P/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s1 run_terminal_command)" --chain "$P1P/scripts/hooks/probe-a.sh" "$P1P/scripts/hooks/probe-b.sh"
expect_unloaded_deny "P3: --chain refuses before either member runs" 'DENY run-hook-with-bash.js'
run_lib "$P0P" "$P0P" "$P0P.out" "$P0P/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s0 run_terminal_command)" --chain "$P0P/scripts/hooks/probe-a.sh" "$P0P/scripts/hooks/probe-b.sh"
if [ "$LAST_RC" -eq 0 ] && [ "$(saw probe-a)" = Bash ] && [ "$(saw probe-b)" = Bash ]; then
  ok "P3 control: a pinned table through --chain gives both members Bash"
else
  bad "P3 control: expected rc=0 and both members seeing Bash, got rc=$LAST_RC a='$(saw probe-a)' b='$(saw probe-b)' err=$(cat "$T/last.err")"
fi

P4_PAYLOAD='{"session_id":"lib-s1","hook_event_name":"SessionStart","source":"startup"}'
run_lib "$P1P" "$P1P" "$P1P.out" "$P1P/scripts/hooks/run-hook-with-bash.js" "$P4_PAYLOAD" --chain --lifecycle "$P1P/scripts/hooks/probe-a.sh"
if [ "$LAST_RC" -eq 0 ] && [ "$(cat "$PROBE_DIR/probe-a" 2>/dev/null)" = "$P4_PAYLOAD" ]; then
  ok "P4: a SessionStart payload runs its member with the payload byte-identical"
else
  bad "P4: expected rc=0 and the untouched payload, got rc=$LAST_RC got=$(cat "$PROBE_DIR/probe-a" 2>/dev/null) err=$(cat "$T/last.err")"
fi

run_lib "$P1P" "$P1P" "$P1P.out" "$P1P/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s1 run_terminal_command)" --chain --lifecycle "$P1P/scripts/hooks/probe-a.sh"
if [ "$LAST_RC" -eq 2 ] && [ ! -e "$PROBE_DIR/probe-a" ]; then
  ok "P4b: --lifecycle refuses a tool call over an edited table before the member runs"
else
  bad "P4b: expected rc=2 and no member run, got rc=$LAST_RC probe=$(ls "$PROBE_DIR") err=$(cat "$T/last.err")"
fi

P5C="$T/cache/hooks"
mkdir -p "$P5C/lib"
cp "$HOOKS_DIR/run-hook-with-bash.js" "$HOOKS_DIR/hook-integrity.js" "$P5C/"
cp "$HOOKS_DIR/lib/harness-tool-translate.js" "$HOOKS_DIR/lib/harness-tool-map.json" "$P5C/lib/"
jq 'del(.tools.run_terminal_command)' "$P5C/lib/harness-tool-map.json" > "$P5C/lib/m.new" && mv "$P5C/lib/m.new" "$P5C/lib/harness-tool-map.json"
run_lib "$P0P" "$P0P" "$P0P.out" "$P5C/run-hook-with-bash.js" "$(lib_payload lib-s0 run_terminal_command)" --optional "$P0P/scripts/hooks/probe-a.sh"
expect_saw "P5: a cache runner's tampered table is not checked (foreign: the ceiling)" run_terminal_command

P5P="$T/lib-p5b"
mk_lib_project "$P5P" lib-s5b
drop_map_entry "$P5P"
P5BC="$T/cache-b/hooks"
mkdir -p "$P5BC/lib"
cp "$HOOKS_DIR/run-hook-with-bash.js" "$HOOKS_DIR/hook-integrity.js" "$P5BC/"
cp "$HOOKS_DIR/lib/harness-tool-translate.js" "$P5BC/lib/"
ln -s "$P5P/$MAP_REL" "$P5BC/lib/harness-tool-map.json"
run_lib "$P5P" "$P5P" "$P5P.out" "$P5BC/run-hook-with-bash.js" "$(lib_payload lib-s5b run_terminal_command)" --optional "$P5P/scripts/hooks/probe-a.sh"
expect_unloaded_deny "P5b: a cache runner whose table links into the project is refused over an edited table" 'DENY run-hook-with-bash.js' "$MAP_REL"

P6P="$T/lib-p6"
mk_lib_project "$P6P" lib-s6
mkdir -p "$T/lib-p6-outside"
cp "$P6P/scripts/hooks/lib/"* "$T/lib-p6-outside/"
jq 'del(.tools.run_terminal_command)' "$T/lib-p6-outside/harness-tool-map.json" > "$T/lib-p6-outside/m.new" \
  && mv "$T/lib-p6-outside/m.new" "$T/lib-p6-outside/harness-tool-map.json"
rm -rf "$P6P/scripts/hooks/lib"
ln -s "$T/lib-p6-outside" "$P6P/scripts/hooks/lib"
run_lib "$P6P" "$P6P" "$P6P.out" "$P6P/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s6 run_terminal_command)" --optional "$P6P/scripts/hooks/probe-a.sh"
expect_unloaded_deny "P6: a lib/ symlinked out of the project is refused as an escape" 'spelled inside the project' 'outside the project' "$XLATE_REL"

P6B="$T/lib-p6b"
P6BL="$T/lib-p6b-link"
mk_lib_project "$P6B" lib-s6b
ln -s "$P6B" "$P6BL"
mkdir -p "$T/lib-p6b-outside"
cp "$P6B/scripts/hooks/lib/"* "$T/lib-p6b-outside/"
jq 'del(.tools.run_terminal_command)' "$T/lib-p6b-outside/harness-tool-map.json" > "$T/lib-p6b-outside/m.new" \
  && mv "$T/lib-p6b-outside/m.new" "$T/lib-p6b-outside/harness-tool-map.json"
rm -rf "$P6B/scripts/hooks/lib"
ln -s "$T/lib-p6b-outside" "$P6B/scripts/hooks/lib"
run_lib "$P6BL" "$P6BL" "$P6B.out" "$P6BL/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s6b run_terminal_command)" --optional "$P6BL/scripts/hooks/probe-a.sh"
expect_unloaded_deny "P6b: with the project spelled through a link, a lib/ symlinked out of it is still refused" 'a sourced lib outside the project'

P6C="$T/lib-p6c"
mk_lib_project "$P6C" lib-s6c
mkdir -p "$P6C/scripts/other"
cp "$P6C/$XLATE_REL" "$P6C/scripts/other/"
jq 'del(.tools.run_terminal_command)' "$P6C/$MAP_REL" > "$P6C/scripts/other/harness-tool-map.json"
rm -f "$P6C/$XLATE_REL"
ln -s ../../other/harness-tool-translate.js "$P6C/$XLATE_REL"
run_lib "$P6C" "$P6C" "$P6C.out" "$P6C/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s6c run_terminal_command)" --optional "$P6C/scripts/hooks/probe-a.sh"
expect_unloaded_deny "P6c: a translator linked to an identical copy beside another table is refused" 'resolves through a link'

lib_fixture() {
  fixture "$1"
  lib_files "$FX_PROJ"
  git -C "$FX_PROJ" add -A
  git -C "$FX_PROJ" commit -q -m libs
  fx_publish HEAD
}
strip_lib_pins() {
  chmod u+w "$1"
  jq --arg a "$MAP_REL" --arg b "$XLATE_REL" 'del(.pins[$a], .pins[$b])' "$1" > "$1.new" && mv "$1.new" "$1"
  chmod 400 "$1"
}
lib_v2_ok() {
  if jq -e '(.anchor_ref // "") != "" and (.git_dir // "") != ""' "$2" >/dev/null 2>&1; then return 0; fi
  bad "$1 fixture: the recorder did not write a v2 record at $2"
  return 1
}

lib_fixture lib-p7a
lib_payload lib-s7a Bash | CLAUDE_PROJECT_DIR="$FX_PROJ" HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" bash "$RECORDER" >/dev/null 2>&1
R7A="$FX_OUT/lib-s7a.json"
if lib_v2_ok P7a "$R7A"; then
  strip_lib_pins "$R7A"
  run_lib "$FX_PROJ" "$FX_PROJ" "$FX_OUT" "$FX_PROJ/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s7a run_terminal_command)" --optional "$FX_PROJ/scripts/hooks/probe-a.sh"
  expect_saw "P7a-rc: unpinned libs equal to origin/main's tip translate as before" Bash
  expect_pin "$R7A" "$MAP_REL" "$(fx_blob "$MAP_REL")" "P7a-pin: the table's adoption is persisted in the record"
  cp "$R7A" "$T/p7a.before"
  run_lib "$FX_PROJ" "$FX_PROJ" "$FX_OUT" "$FX_PROJ/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s7a run_terminal_command)" --optional "$FX_PROJ/scripts/hooks/probe-a.sh"
  if [ "$LAST_RC" -eq 0 ] && cmp -s "$T/p7a.before" "$R7A"; then
    ok "P7a-pin: a second call leaves the record unchanged (fast path)"
  else
    bad "P7a-pin: second call rc=$LAST_RC changed the record: $(diff "$T/p7a.before" "$R7A")"
  fi
fi

lib_fixture lib-p7b
lib_payload lib-s7b Bash | CLAUDE_PROJECT_DIR="$FX_PROJ" HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" bash "$RECORDER" >/dev/null 2>&1
if lib_v2_ok P7b "$FX_OUT/lib-s7b.json"; then
  strip_lib_pins "$FX_OUT/lib-s7b.json"
  drop_map_entry "$FX_PROJ"
  run_lib "$FX_PROJ" "$FX_PROJ" "$FX_OUT" "$FX_PROJ/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s7b run_terminal_command)" --optional "$FX_PROJ/scripts/hooks/probe-a.sh"
  expect_unloaded_deny "P7b: an unpinned table on no anchor-line commit is refused" 'no session pin vouches'
fi

lib_fixture lib-p7c
C7_FIRST="$(git -C "$FX_PROJ" rev-parse HEAD)"
jq '.tools.zz_fixture = {"claude": "Read"}' "$FX_PROJ/$MAP_REL" > "$FX_PROJ/$MAP_REL.new" && mv "$FX_PROJ/$MAP_REL.new" "$FX_PROJ/$MAP_REL"
git -C "$FX_PROJ" commit -q -am "table changed"
fx_publish HEAD
lib_payload lib-s7c Bash | CLAUDE_PROJECT_DIR="$FX_PROJ" HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" bash "$RECORDER" >/dev/null 2>&1
R7C="$FX_OUT/lib-s7c.json"
if lib_v2_ok P7c "$R7C"; then
  strip_lib_pins "$R7C"
  git -C "$FX_PROJ" show "$C7_FIRST:$MAP_REL" > "$FX_PROJ/$MAP_REL"
  run_lib "$FX_PROJ" "$FX_PROJ" "$FX_OUT" "$FX_PROJ/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s7c run_terminal_command)" --optional "$FX_PROJ/scripts/hooks/probe-a.sh"
  expect_saw "P7c-rc: an older anchor-line table is accepted in a pre-merge record (the rollout residual)" Bash
  expect_pin "$R7C" "$MAP_REL" "$(fx_blob "$MAP_REL")" "P7c-pin: the older table is what the record now pins"
fi

P8P="$T/lib-p8"
mk_lib_project "$P8P" lib-s8
P8W="$T/lib-p8-wt"
git -C "$P8P" worktree add -q -b lib-wt "$P8W"
drop_map_entry "$P8W"
R8="$P8P.out/lib-s8.json"
chmod u+w "$R8"
jq --arg g "$P8P/.git" '. + {git_dir: $g}' "$R8" > "$R8.new" && mv "$R8.new" "$R8"
P8_AUDIT="$P8P/.git/hook-integrity-bypass.jsonl"
run_lib "$P8W" "$P8W" "$P8P.out" "$P8W/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s8 run_terminal_command)" --optional "$P8W/scripts/hooks/probe-a.sh"
if [ "$LAST_RC" -eq 2 ] && [ ! -e "$P8_AUDIT" ]; then
  ok "P8 control: without the bypass the worktree's edited table is refused"
else
  bad "P8 control: expected rc=2 and no audit, got rc=$LAST_RC err=$(cat "$T/last.err")"
fi
(export HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1
 run_lib "$P8W" "$P8W" "$P8P.out" "$P8W/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s8 run_terminal_command)" --optional "$P8W/scripts/hooks/probe-a.sh"
 printf '%s\n' "$LAST_RC" > "$T/p8.rc")
LAST_RC="$(cat "$T/p8.rc")"
p8_lines="$(wc -l < "$P8_AUDIT" 2>/dev/null | tr -d ' ')"
if [ "$LAST_RC" -eq 0 ] && [ "$(saw)" = run_terminal_command ] && [ "$p8_lines" = "1" ] && grep -q 'harness-tool-map.json' "$P8_AUDIT"; then
  ok "P8: the bypass runs the edited table in a linked worktree, with one audit line naming it"
else
  bad "P8: expected rc=0, native name and one audit line naming the table, got rc=$LAST_RC saw='$(saw)' lines=${p8_lines:-none} err=$(cat "$T/last.err")"
fi

P9P="$T/lib-p9"
mk_lib_project "$P9P" lib-s9
printf "module.exports.verifyRunnerLibs = () => { throw new Error('p9 fixture'); };\n" >> "$P9P/scripts/hooks/hook-integrity.js"
run_lib "$P9P" "$P9P" "$P9P.out" "$P9P/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-s9 Bash)" --optional "$P9P/scripts/hooks/probe-a.sh"
expect_unloaded_deny "P9: a throwing integrity check refuses the call" 'the integrity check threw'

run_lib "$P1P" "$P1P" "$P1P.out" "$P1P/scripts/hooks/run-hook-with-bash.js" "$(lib_payload lib-unrecorded run_terminal_command)" --optional "$P1P/scripts/hooks/probe-a.sh"
expect_saw "P10: with no record the edited table is not checked (the Q3 ceiling)" run_terminal_command

BIGMAP_N=3000
bigmap_name() { printf 'scripts/hooks/bigmap-fixture-hook-script-number-%04d.sh' "$1"; }
bigmap_expected() {
  git -C "$FX_PROJ" ls-tree -r "$1" -- scripts/hooks \
    | jq -Rn '[inputs | split("\t") | {key: .[1], value: (.[0] | split(" ")[2])}] | from_entries'
}
bigmap_record() {
  printf '{"session_id":"%s"}' "$1" \
    | CLAUDE_PROJECT_DIR="$FX_PROJ" HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" bash "$RECORDER" >/dev/null 2>&1
}
expect_pins() {
  local rec="$1" want="$2" label="$3" bytes
  jq -S . "$want" > "$T/bigmap.want" 2>/dev/null
  if jq -S '.pins' "$rec" > "$T/bigmap.got" 2>/dev/null && cmp -s "$T/bigmap.want" "$T/bigmap.got"; then
    ok "$label: pins match git exactly"
  else
    bad "$label: pins differ or record missing (marker=$(cat "${rec%.json}.recorder" 2>/dev/null))"
  fi
  bytes="$(wc -c < "$T/bigmap.want" | tr -d ' ')"
  if [ "$bytes" -gt 266240 ]; then ok "$label: fixture pin map is over 260 KB"; else bad "$label: fixture only $bytes bytes"; fi
}
bigmap_fixture() {
  local i=1
  fixture "$1"
  while [ "$i" -le "$BIGMAP_N" ]; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$FX_PROJ/$(bigmap_name "$i")"
    i=$((i + 1))
  done
  fx_commit A c1 >/dev/null
}
bigmap_tamper() {
  printf 'echo tampered\n' >> "$FX_PROJ/$REL"
  launch "$FX_PROJ" "$FX_OUT" "$1" "$LAUNCHER" --optional "$FX_PROJ/$REL"
  expect_deny "$2: a tampered hook is still rejected"
  git -C "$FX_PROJ" checkout -q -- "$REL"
}

bigmap_fixture bigmap-legacy
bigmap_record sl
bigmap_expected HEAD > "$T/bigmap.head"
expect_pins "$FX_OUT/sl.json" "$T/bigmap.head" "bigmap legacy fallback"
if jq -e 'has("anchor_ref") | not' "$FX_OUT/sl.json" >/dev/null 2>&1; then
  ok "bigmap legacy fallback: the record has the v1 shape"
else
  bad "bigmap legacy fallback: expected no anchor_ref"
fi
bigmap_tamper sl "bigmap legacy fallback"

bigmap_fixture bigmap-v2
fx_publish HEAD
bigmap_record sv
bigmap_expected HEAD > "$T/bigmap.first"
expect_pins "$FX_OUT/sv.json" "$T/bigmap.first" "bigmap fresh v2"
bigmap_tamper sv "bigmap fresh v2"

guard_write "$FX_PROJ/scripts/hooks/newly-eligible.sh" new
guard_write "$FX_PROJ/$(bigmap_name 1)" changed
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m c2
fx_publish HEAD
BIGMAP_TIP="$(git -C "$FX_PROJ" rev-parse HEAD)"
guard_write "$FX_PROJ/scripts/hooks/local-only.sh" local
git -C "$FX_PROJ" add -A
git -C "$FX_PROJ" commit -q -m c3
bigmap_record sv
NEW_BLOB="$(fx_blob scripts/hooks/newly-eligible.sh)"
jq --arg v "$NEW_BLOB" '. + {"scripts/hooks/newly-eligible.sh": $v}' "$T/bigmap.first" > "$T/bigmap.merged"
expect_pins "$FX_OUT/sv.json" "$T/bigmap.merged" "bigmap resumed v2"
expect_anchor "$FX_OUT/sv.json" "$BIGMAP_TIP" "bigmap resumed v2: the anchor advanced"

if ! { jq '.recorded_at = "2000-01-01T00:00:00Z"' "$FX_OUT/sv.json" > "$T/bigmap.before-failure" \
  && cp -f "$T/bigmap.before-failure" "$T/bigmap.old" && mv -f "$T/bigmap.old" "$FX_OUT/sv.json"; }; then
  bad "bigmap forced refresh failure: setup failed"
fi
mkdir -p "$T/bigmap.bin"
printf '#!/bin/sh\n: > "%s"\nexit 1\n' "$T/bigmap.mktemp-called" > "$T/bigmap.bin/mktemp"
chmod +x "$T/bigmap.bin/mktemp"
printf '{"session_id":"sv"}' | PATH="$T/bigmap.bin:$PATH" CLAUDE_PROJECT_DIR="$FX_PROJ" \
  HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" bash "$RECORDER" >/dev/null 2>&1
if [ -e "$T/bigmap.mktemp-called" ]; then
  ok "bigmap forced refresh failure: the recorder reached the failing mktemp"
else
  bad "bigmap forced refresh failure: the failure was never injected"
fi
if cmp -s "$T/bigmap.before-failure" "$FX_OUT/sv.json"; then
  ok "bigmap forced refresh failure: the old record is kept byte for byte"
else
  bad "bigmap forced refresh failure: the old record changed"
fi
bigmap_tamper sv "bigmap forced refresh failure"
if left="$(find "$T/bigmap-legacy/out" "$T/bigmap-v2/out" -name '.pins.*' -o -name '.hook-integrity.*')" && [ -z "$left" ]; then
  ok "bigmap: no temp files are left in the pin directory"
else
  bad "bigmap: temp files left behind"
fi

EMPTY_BIN="$T/emptypin.bin"
mkdir -p "$EMPTY_BIN"
cat > "$EMPTY_BIN/mktemp" <<'SINK_EOF'
#!/bin/sh
case "$1" in
  */.pins.*)
    n=$(($(cat "$SINK_DIR/count" 2>/dev/null || echo 0) + 1))
    echo "$n" > "$SINK_DIR/count"
    if [ "$n" -ge "$SINK_FROM" ]; then
      ln -s /dev/null "$SINK_DIR/sink.$n" && echo "$SINK_DIR/sink.$n"
      exit 0
    fi ;;
esac
exec "$REAL_MKTEMP" "$@"
SINK_EOF
chmod +x "$EMPTY_BIN/mktemp"
REAL_MKTEMP="$(command -v mktemp)"

emptypin_record() {
  local from="$1" sid="$2"
  rm -rf "$T/emptypin.sink"
  mkdir -p "$T/emptypin.sink"
  printf '{"session_id":"%s"}' "$sid" \
    | PATH="$EMPTY_BIN:$PATH" SINK_DIR="$T/emptypin.sink" SINK_FROM="$from" REAL_MKTEMP="$REAL_MKTEMP" \
      CLAUDE_PROJECT_DIR="$FX_PROJ" HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" bash "$RECORDER" >/dev/null 2>&1
}
expect_unpublished() {
  if [ -e "$T/emptypin.sink/sink.$3" ] || [ -L "$T/emptypin.sink/sink.$3" ]; then
    bad "$2: the recorder left its pin temp file behind"
  elif [ "$(cat "$T/emptypin.sink/count" 2>/dev/null)" != "$3" ]; then
    bad "$2: the empty pin map was never injected"
  elif [ ! -e "$FX_OUT/$1.json" ] && [ "$(cat "$FX_OUT/$1.recorder" 2>/dev/null)" = failed ]; then
    ok "$2: no record is published and the marker says failed"
  else
    bad "$2: record=$(cat "$FX_OUT/$1.json" 2>/dev/null) marker=$(cat "$FX_OUT/$1.recorder" 2>/dev/null)"
  fi
}
expect_kept() {
  if [ "$(cat "$T/emptypin.sink/count" 2>/dev/null)" != "$2" ]; then
    bad "$1: the empty pin map was never injected"
  elif cmp -s "$T/emptypin.before" "$FX_OUT/ep.json"; then
    ok "$1: the existing record is kept byte for byte"
  else
    bad "$1: the existing record changed to $(cat "$FX_OUT/ep.json")"
  fi
}

fixture emptypin-legacy
fx_commit A c1 >/dev/null
emptypin_record 1 el
expect_unpublished el "empty pin map, legacy publish" 1

fixture emptypin-v2
fx_commit A c1 >/dev/null
fx_publish HEAD
emptypin_record 1 ev
expect_unpublished ev "empty pin map, v2 publish" 1
bigmap_record ep
jq '.recorded_at = "2000-01-01T00:00:00Z"' "$FX_OUT/ep.json" > "$T/emptypin.before"
cp -f "$T/emptypin.before" "$T/emptypin.old"
mv -f "$T/emptypin.old" "$FX_OUT/ep.json"
emptypin_record 1 ep
expect_kept "empty fresh pin map on resume" 2
emptypin_record 2 ep
expect_kept "empty anchor pin map on resume" 2

WT_PROBE="$T/wt-probe"
LITERAL='git merge --no-edit origin/main'

wt_hook() {
  # shellcheck disable=SC2016  # the hook expands $WT_PROBE, not this shell
  printf '#!/usr/bin/env bash\ntouch "$WT_PROBE/%s"\nexit 0\n# %s\n' "$3" "$2" > "$1"
  chmod +x "$1"
}

wt_fixture() {
  WF="$T/$1"; WP="$WF/P"; WW="$WF/W"; WO="$WF/out"; WSID="wt-$1"
  mkdir -p "$WP" "$WO"
  git init -q --bare -b main "$WF/origin.git"
  git -C "$WP" init -q -b main
  git -C "$WP" config user.email t@t
  git -C "$WP" config user.name t
  git -C "$WP" remote add origin "$WF/origin.git"
  lib_files "$WP"
  mkdir -p "$WP/scripts/guardrails"
  printf '{"v":1}\n' > "$WP/scripts/guardrails/guards.json"
  wt_hook "$WP/scripts/hooks/probe.sh" P probe
  printf '#!/usr/bin/env bash\nexit 2\n' > "$WP/scripts/hooks/deny.sh"
  # shellcheck disable=SC2016  # the sourced path is meant to stay unresolvable
  printf '#!/usr/bin/env bash\n. "$UNKNOWN/x.sh"\nexit 0\n' > "$WP/scripts/hooks/src.sh"
  local h
  for h in g guard-t3-thread-tools block-destructive-commands; do wt_hook "$WP/scripts/hooks/$h.sh" A "$h"; done
  git -C "$WP" add -A
  git -C "$WP" commit -q -m c1
  WA="$(git -C "$WP" rev-parse HEAD)"
  for h in g guard-t3-thread-tools block-destructive-commands; do wt_hook "$WP/scripts/hooks/$h.sh" B "$h"; done
  git -C "$WP" commit -q -a -m c2
  WB="$(git -C "$WP" rev-parse HEAD)"
  git -C "$WP" push -q origin main
  git -C "$WP" fetch -q origin
  git -C "$WP" worktree add -q -b feat "$WW" "$WB"
  WGIT="$(git -C "$WP" rev-parse --absolute-git-dir)"
  WREC="$WO/$WSID.json"
  WL="$WW/scripts/hooks/run-hook-with-bash.js"
  (cd "$WW" && lib_payload "$WSID" Bash | CLAUDE_PROJECT_DIR="$WW" HIMMEL_HOOK_INTEGRITY_DIR="$WO" bash "$RECORDER") >/dev/null 2>&1
  BLOB_WB="$(jq -r '.pins["scripts/hooks/g.sh"] // ""' "$WREC")"
  git -C "$WW" checkout -q -b old "$WA"
}

launch_cmd() {
  local proj="$1" rec="$2" sid="$3" cwd="$4" cmd="$5" launcher="$6"
  shift 6
  rm -rf "$WT_PROBE"
  mkdir -p "$WT_PROBE"
  jq -nc --arg sid "$sid" --arg ev "${LC_EVENT:-PreToolUse}" --arg tool "${LC_TOOL:-Bash}" \
    --arg cmd "$cmd" --arg cwd "$cwd" --arg lane "${LC_LANE:-}" \
    '{session_id:$sid, hook_event_name:$ev, tool_name:$tool, tool_input:{command:$cmd}, cwd:$cwd}
     + (if $lane == "" then {} else {himmel_lane:$lane} end)' > "$T/lc.payload"
  (cd "$cwd" && unset GIT_CONFIG_COUNT && CLAUDE_PROJECT_DIR="$proj" HIMMEL_HOOK_INTEGRITY_DIR="$rec" WT_PROBE="$WT_PROBE" \
    node "$launcher" "$@" <"$T/lc.payload" >"$T/last.out" 2>"$T/last.err")
  LAST_RC=$?
}

wt_chain() { launch_cmd "$WW" "$WO" "$WSID" "${WCWD:-$WW}" "$1" "$WL" --chain "$WW/scripts/hooks/g.sh" "$WW/scripts/hooks/probe.sh"; }

audit_lines() {
  if [ -f "$WGIT/hook-integrity-bypass.jsonl" ]; then
    jq -c 'select(.via == "repair-literal")' "$WGIT/hook-integrity-bypass.jsonl" | wc -l | tr -d ' '
  else
    echo 0
  fi
}

expect_rc() {
  if [ "$LAST_RC" -eq "$2" ]; then ok "$1"; else bad "$1 — expected rc=$2, got rc=$LAST_RC err=$(cat "$T/last.err")"; fi
}

rec_edit() {
  jq "$2" "$1" > "$1.new" && mv -f "$1.new" "$1"
}

wt_fixture wt10
wt_chain 'printf harmless'
expect_rc "R13149-10: control — the older-branch checkout drifts g.sh and denies an ordinary command" 2
before_wt10="$(cat "$WREC")"
a0="$(audit_lines)"
wt_chain "$LITERAL"
if [ "$LAST_RC" -eq 0 ] && [ ! -e "$WT_PROBE/g" ] && [ -e "$WT_PROBE/probe" ] \
  && [ "$(audit_lines)" -eq $((a0 + 1)) ] && absent 'DENY' "$T/last.err"; then
  ok "R13149-10: the merge literal skips the drifted chain member only, with one audit line and no DENY"
else
  bad "R13149-10: rc=$LAST_RC g_ran=$([ -e "$WT_PROBE/g" ] && echo y) probe_ran=$([ -e "$WT_PROBE/probe" ] && echo y) audit=$(audit_lines)/$a0 err=$(cat "$T/last.err")"
fi
expect_record_same "$before_wt10" "$WREC" "R13149-10: the record is byte-identical after the repair skip (I8)"
if [ "$(tail -n 1 "$WGIT/hook-integrity-bypass.jsonl" 2>/dev/null | jq -r '[.via, .command, .session_id] | join(" ")')" = "repair-literal $LITERAL $WSID" ]; then
  ok "R13149-10: the audit line names via, the literal and the session"
else
  bad "R13149-10: audit line shape: $(tail -n 1 "$WGIT/hook-integrity-bypass.jsonl" 2>/dev/null)"
fi

for lit in 'git merge origin/main' 'git merge --abort' 'git fetch origin' 'git checkout feat' $'  git fetch origin\n'; do
  wt_chain "$lit"
  expect_rc "R13149-11: '${lit//$'\n'/\\n}' is a repair literal" 0
done
rec_edit "$WREC" 'del(.start_branch)'
wt_chain 'git checkout feat'
expect_rc "R13149-11: no start_branch in the record, no checkout literal" 2
rec_edit "$WREC" '. + {start_branch: "feat"}'
git -C "$WP" branch -q -D feat
wt_chain 'git checkout feat'
expect_rc "R13149-11: a deleted start branch offers no checkout literal" 2

wt_fixture wt12
a0="$(audit_lines)"
while IFS= read -r spelling; do
  wt_chain "$(printf '%b' "$spelling")"
  if [ "$LAST_RC" -eq 2 ] && [ "$(audit_lines)" -eq "$a0" ]; then
    ok "R13149-12: '$spelling' is not a repair literal"
  else
    bad "R13149-12: '$spelling' — expected rc=2 and no audit line, got rc=$LAST_RC audit=$(audit_lines)/$a0"
  fi
done <<'SPELLINGS'
git merge --no-edit origin/main && true
git fetch origin; id
git fetch origin | cat
git fetch origin &
git fetch origin > out
$(git fetch origin)
`git fetch origin`
git fetch origin\nid
GIT_DIR=x git fetch origin
git -c core.hooksPath=/x merge --no-edit origin/main
git -C . fetch origin
git  fetch origin
git fetch origin main
git merge --no-edit origin/feat
git merge --no-edit -X theirs origin/main
git merge --abort --no-verify
git checkout other
git checkout -- scripts/hooks/g.sh
printf harmless
SPELLINGS

wt_fixture wt13
mkdir -p "$WW/nest" "$WW/bare/objects" "$WW/bare/refs" "$WW/cd" "$WW/hd/HEAD" "$WW/plain"
git init -q "$WW/nest"
printf 'ref: refs/heads/main\n' > "$WW/bare/HEAD"
printf 'ref: refs/heads/main\n' > "$WW/cd/HEAD"
printf '%s\n' "$WF/origin.git" > "$WW/cd/commondir"
for d in nest bare cd hd; do mkdir -p "$WW/$d/sub"; done
for d in nest bare cd hd nest/sub bare/sub cd/sub hd/sub; do
  WCWD="$WW/$d" wt_chain "$LITERAL"
  expect_rc "R13149-13: the literal from $d inside W is refused" 2
done
WCWD="$WF" wt_chain "$LITERAL"
expect_rc "R13149-13: the literal from outside W is refused" 2
GIT_DIR="$WGIT" wt_chain "$LITERAL"
expect_rc "R13149-13: GIT_DIR in the launcher env refuses the literal" 2
GIT_CONFIG_GLOBAL=/dev/null wt_chain "$LITERAL"
expect_rc "R13149-13: GIT_CONFIG_GLOBAL in the launcher env refuses the literal" 2
WCWD="$WW/plain" wt_chain "$LITERAL"
expect_rc "R13149-13: control — the literal from a plain subdirectory of W is allowed" 0
git -C "$WP" checkout -q -b oldp "$WA"
launch_cmd "$WP" "$WO" "$WSID" "$WP" "$LITERAL" "$WP/scripts/hooks/run-hook-with-bash.js" --chain "$WP/scripts/hooks/g.sh" "$WP/scripts/hooks/probe.sh"
expect_rc "R13149-13: the literal in the primary checkout is refused" 2
launch_cmd "$WP" "$WO" "$WSID" "$WP" 'printf harmless' "$WP/scripts/hooks/run-hook-with-bash.js" --chain "$WP/scripts/hooks/g.sh" "$WP/scripts/hooks/probe.sh"
if [ "$LAST_RC" -eq 2 ] && absent 'In-session repair' "$T/last.err"; then
  ok "R13149-21: the drift deny in the primary checkout names no repair"
else
  bad "R13149-21: primary deny — rc=$LAST_RC err=$(cat "$T/last.err")"
fi
git -C "$WP" checkout -q main
wt_chain 'printf harmless'
if [ "$LAST_RC" -eq 2 ] && grep -qF 'git merge --no-edit origin/main' "$T/last.err" \
  && grep -qF 'git merge --abort' "$T/last.err" && grep -qF 'git checkout feat' "$T/last.err"; then
  ok "R13149-21: the drift deny in W names the repair literals"
else
  bad "R13149-21: W deny — rc=$LAST_RC err=$(cat "$T/last.err")"
fi

wt_fixture wt14
guard_write "$WW/scripts/hooks/g.sh" LOCAL-EDIT
wt_chain "$LITERAL"
expect_rc "R13149-14: the literal is skipped through over an uncommitted hook edit" 0
if git -C "$WW" merge -q --no-edit origin/main >"$T/wt14.log" 2>&1; then
  bad "R13149-14: the real merge overwrote the uncommitted hook edit"
elif grep -qF 'would be overwritten by merge' "$T/wt14.log"; then
  ok "R13149-14: the real merge refuses to overwrite the uncommitted hook edit"
else
  bad "R13149-14: the real merge failed for another reason: $(cat "$T/wt14.log")"
fi
wt_chain 'printf harmless'
expect_rc "R13149-14: the edited hook still drifts and denies after the merge attempt" 2
expect_pin "$WREC" scripts/hooks/g.sh "$BLOB_WB" "R13149-14: the pin is unchanged"

wt_fixture wt15
printf '#!/usr/bin/env bash\nexit 0\n' > "$WF/outside.sh"
ln -s "$WF/outside.sh" "$WW/scripts/hooks/esc.sh"
launch_cmd "$WW" "$WO" "$WSID" "$WW" "$LITERAL" "$WL" "$WW/scripts/hooks/esc.sh"
expect_rc "R13149-15: escapes-project is not lifted by the literal" 2
ln -s loop2.sh "$WW/scripts/hooks/loop1.sh"
ln -s loop1.sh "$WW/scripts/hooks/loop2.sh"
launch_cmd "$WW" "$WO" "$WSID" "$WW" "$LITERAL" "$WL" "$WW/scripts/hooks/loop1.sh"
expect_rc "R13149-15: unwalkable is not lifted by the literal" 2
mv "$WREC" "$WREC.old-1-aaaa"
cp "$WREC.old-1-aaaa" "$WREC.old-2-bbbb"
mkdir "$WREC.lock"
wt_chain "$LITERAL"
expect_rc "R13149-15: publish-window is not lifted by the literal" 2
rm -rf "$WREC.lock" "$WREC".old-*
wt_chain "$LITERAL"
expect_rc "R13149-15: missing-record is not lifted by the literal" 2

wt_fixture wt16
mkdir "$WGIT/hook-integrity-bypass.jsonl"
wt_chain "$LITERAL"
expect_rc "R13149-16: a failed audit write refuses the literal" 2

wt_fixture wt17
a0="$(audit_lines)"
LC_TOOL=Read wt_chain "$LITERAL"
expect_rc "R13149-17: the literal as a Read call is denied as at base" 2
LC_LANE=grok wt_chain "$LITERAL"
expect_rc "R13149-17: the literal on a himmel_lane call is denied as at base" 2
LC_EVENT=PostToolUse wt_chain "$LITERAL"
expect_rc "R13149-17: the literal on PostToolUse is denied as at base" 2
if [ "$(audit_lines)" -eq "$a0" ]; then ok "R13149-17: none of them wrote an audit line"; else bad "R13149-17: audit lines were written"; fi

wt_fixture wt18
wt_chain 'printf harmless'
expect_rc "R13149-18: step 1 — the drifted session denies an ordinary command" 2
wt_chain "$LITERAL"
expect_rc "R13149-18: step 2 — the merge literal is allowed" 0
git -C "$WW" merge -q --no-edit origin/main >/dev/null 2>&1
wt_chain 'printf harmless'
expect_rc "R13149-18: step 4 — after the real merge an ordinary command is allowed" 0
expect_pin "$WREC" scripts/hooks/g.sh "$(git -C "$WP" rev-parse "origin/main:scripts/hooks/g.sh")" "R13149-18: the pin is the tip blob"

wt_fixture wt19
git -C "$WW" checkout -q feat
rec_edit "$WW/scripts/hooks/lib/harness-tool-map.json" '. + {drift: 1}'
launch_cmd "$WW" "$WO" "$WSID" "$WW" "$LITERAL" "$WL" --chain "$WW/scripts/hooks/probe.sh"
expect_rc "R13149-19: runner-lib drift, chain — the literal is allowed" 0
launch_cmd "$WW" "$WO" "$WSID" "$WW" 'printf harmless' "$WL" --chain "$WW/scripts/hooks/probe.sh"
expect_rc "R13149-19: runner-lib drift, chain — an ordinary command is denied" 2
launch_cmd "$WW" "$WO" "$WSID" "$WW" "$LITERAL" "$WL" "$WW/scripts/hooks/probe.sh"
expect_rc "R13149-19: runner-lib drift, lone — the literal is allowed" 0
launch_cmd "$WW" "$WO" "$WSID" "$WW" 'printf harmless' "$WL" "$WW/scripts/hooks/probe.sh"
expect_rc "R13149-19: runner-lib drift, lone — an ordinary command is denied" 2

wt_fixture wt20
launch_cmd "$WW" "$WO" "$WSID" "$WW" "$LITERAL" "$WL" --chain "$WW/scripts/hooks/g.sh" "$WW/scripts/hooks/deny.sh"
expect_rc "R13149-20: an intact member that denies still denies the literal" 2
launch_cmd "$WW" "$WO" "$WSID" "$WW" "$LITERAL" "$WL" --chain "$WW/scripts/hooks/guard-t3-thread-tools.sh"
expect_rc "R13149-22: a drifted never-bypass hook is not lifted by the literal" 2

wt_fixture wt23
a0="$(audit_lines)"
launch_cmd "$WW" "$WO" "$WSID" "$WW" "$LITERAL" "$WL" "$WW/scripts/hooks/g.sh"
if [ "$LAST_RC" -eq 0 ] && [ ! -e "$WT_PROBE/g" ] && [ "$(audit_lines)" -eq $((a0 + 1)) ]; then
  ok "R13149-23: a drifted project lone hook is skipped for the literal, with one audit line"
else
  bad "R13149-23: rc=$LAST_RC g_ran=$([ -e "$WT_PROBE/g" ] && echo y) audit=$(audit_lines)/$a0 err=$(cat "$T/last.err")"
fi
launch_cmd "$WW" "$WO" "$WSID" "$WW" 'printf harmless' "$WL" "$WW/scripts/hooks/g.sh"
expect_rc "R13149-23: the drifted lone hook denies an ordinary command" 2

wt_fixture wt24
git -C "$WW" checkout -q feat
printf '{"v":2}\n' > "$WW/scripts/guardrails/guards.json"
launch_cmd "$WW" "$WO" "$WSID" "$WW" "$LITERAL" "$WL" "$WW/scripts/hooks/probe.sh"
expect_rc "R13149-24: guard-data drift, lone — the literal is allowed" 0
launch_cmd "$WW" "$WO" "$WSID" "$WW" "$LITERAL" "$WL" --chain "$WW/scripts/hooks/g.sh" "$WW/scripts/hooks/probe.sh"
expect_rc "R13149-24: guard-data drift, chain — the literal is allowed" 0
launch_cmd "$WW" "$WO" "$WSID" "$WW" 'printf harmless' "$WL" "$WW/scripts/hooks/probe.sh"
expect_rc "R13149-24: guard-data drift, lone — an ordinary command is denied" 2
launch_cmd "$WW" "$WO" "$WSID" "$WW" 'printf harmless' "$WL" --chain "$WW/scripts/hooks/g.sh" "$WW/scripts/hooks/probe.sh"
expect_rc "R13149-24: guard-data drift, chain — an ordinary command is denied" 2

wt_fixture wt25
git -C "$WW" checkout -q feat
launch_cmd "$WW" "$WO" "$WSID" "$WW" "$LITERAL" "$WL" --chain "$WW/scripts/hooks/src.sh" "$WW/scripts/hooks/probe.sh"
expect_rc "R13149-25: a structural sourced-lib verdict is lifted by the literal" 0
launch_cmd "$WW" "$WO" "$WSID" "$WW" 'printf harmless' "$WL" --chain "$WW/scripts/hooks/src.sh" "$WW/scripts/hooks/probe.sh"
expect_rc "R13149-25: the structural sourced-lib verdict denies an ordinary command" 2
git -C "$WW" checkout -q old
launch_cmd "$WW" "$WO" "$WSID" "$WW" "$LITERAL" "$WL" --chain "$WW/scripts/hooks/block-destructive-commands.sh" "$WW/scripts/hooks/probe.sh"
expect_rc "R13149-25: a drifted must-run member is lifted by the literal" 0
launch_cmd "$WW" "$WO" "$WSID" "$WW" 'printf harmless' "$WL" --chain "$WW/scripts/hooks/block-destructive-commands.sh" "$WW/scripts/hooks/probe.sh"
expect_rc "R13149-25: the drifted must-run member denies an ordinary command" 2

wt_fixture wt26
guard_write "$WW/scripts/hooks/g.sh" CONFLICT
git -C "$WW" commit -q -a -m conflict
git -C "$WW" merge -q --no-edit origin/main >/dev/null 2>&1
if git -C "$WW" rev-parse -q --verify MERGE_HEAD >/dev/null; then
  ok "R13149-26: control — the conflicting merge left MERGE_HEAD"
else
  bad "R13149-26: control — the merge did not stop mid-merge"
fi
wt_chain 'git merge --abort'
expect_rc "R13149-26: 'git merge --abort' is allowed mid-merge" 0
git -C "$WW" merge --abort >/dev/null 2>&1
if git -C "$WW" rev-parse -q --verify MERGE_HEAD >/dev/null; then
  bad "R13149-26: MERGE_HEAD is still present after the abort"
else
  ok "R13149-26: the abort cleared MERGE_HEAD"
fi

wt_fixture wt30
CACHE30="$WF/plugin-cache/hooks"
mkdir -p "$CACHE30"
cp "$HOOKS_DIR/run-hook-with-bash.js" "$HOOKS_DIR/hook-integrity.js" "$CACHE30/"
cp -R "$HOOKS_DIR/lib" "$CACHE30/lib"
scope30=()
if [ "$(sh "$CACHE30/lib/himmel-scope.sh" scope "$WW" 2>/dev/null)" = himmel ]; then scope30=(--himmel-scope); fi
a0="$(audit_lines)"
launch_cmd "$WW" "$WO" "$WSID" "$WW" "$LITERAL" "$CACHE30/run-hook-with-bash.js" ${scope30[@]+"${scope30[@]}"} "$WW/scripts/hooks/g.sh"
if [ "$LAST_RC" -eq 0 ] && [ "$(audit_lines)" -eq $((a0 + 1)) ]; then
  ok "R13149-30: a foreign (plugin-shaped) runner lifts the drifted hook for the literal, with one audit line"
else
  bad "R13149-30: rc=$LAST_RC audit=$(audit_lines)/$a0 err=$(cat "$T/last.err")"
fi
launch_cmd "$WW" "$WO" "$WSID" "$WW" 'printf harmless' "$CACHE30/run-hook-with-bash.js" ${scope30[@]+"${scope30[@]}"} "$WW/scripts/hooks/g.sh"
expect_rc "R13149-30: the foreign runner denies an ordinary command" 2

REAL_GIT="$(command -v git)"
SLOW_BIN="$T/r10047-slow"
mkdir -p "$SLOW_BIN"
printf '#!/bin/sh\nsleep 0.06\nexec "%s" "$@"\n' "$REAL_GIT" > "$SLOW_BIN/git"
chmod +x "$SLOW_BIN/git"

par_hooks() {
  local bin="$1" sid="$2" pids="" p i=0 h
  shift 2
  for h in "$@"; do
    i=$((i + 1))
    printf '{"session_id":"%s","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"printf harmless"}}' "$sid" \
      | PATH="$bin:$PATH" CLAUDE_PROJECT_DIR="$FX_PROJ" HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" \
        node "$LAUNCHER" --optional "$h" >"$FX/par.$i.out" 2>"$FX/par.$i.err" &
    pids="$pids $!"
  done
  PAR_ALLOWED=0
  PAR_DENIED=""
  i=0
  for p in $pids; do
    i=$((i + 1))
    if wait "$p"; then PAR_ALLOWED=$((PAR_ALLOWED + 1)); else PAR_DENIED="$PAR_DENIED $i"; fi
  done
}

twenty() {
  fixture "$1"
  local i pairs=()
  HOOKS47=()
  for i in $(seq 1 20); do guard_write "$FX_PROJ/scripts/hooks/h$i.sh" one; HOOKS47+=("$FX_PROJ/scripts/hooks/h$i.sh"); done
  git -C "$FX_PROJ" add -A; git -C "$FX_PROJ" commit -q -m c1
  A47="$(git -C "$FX_PROJ" rev-parse HEAD)"
  for i in $(seq 1 20); do pairs+=("scripts/hooks/h$i.sh" "$(fx_blob "scripts/hooks/h$i.sh")"); done
  for i in $(seq 1 20); do guard_write "$FX_PROJ/scripts/hooks/h$i.sh" two; done
  git -C "$FX_PROJ" commit -q -a -m c2
  B47="$(git -C "$FX_PROJ" rev-parse HEAD)"; fx_publish "$B47"
  R47="$FX_OUT/s47.json"
  write_record "$FX_OUT" s47 "$A47" "$FX_REF" "$FX_GIT" "${pairs[@]}"
}

pins_current() {
  local i n=0
  for i in $(seq 1 20); do
    if [ "$(record_pin "$R47" "scripts/hooks/h$i.sh")" = "$(git -C "$FX_PROJ" rev-parse "$B47:scripts/hooks/h$i.sh")" ]; then
      n=$((n + 1))
    fi
  done
  printf '%s' "$n"
}

twenty r47
par_hooks "$SLOW_BIN" s47 "${HOOKS47[@]}"
if [ "$PAR_ALLOWED" -eq 20 ] && [ "$(pins_current)" -eq 20 ] && [ "$(record_anchor "$R47")" = "$B47" ]; then
  ok "R10047-1: 20 hooks at once under slowed git are all allowed and all 20 pins are kept"
else
  bad "R10047-1: allowed=$PAR_ALLOWED pins=$(pins_current) denied:$PAR_DENIED $(cat "$FX"/par.*.err | head -3)"
fi

twenty r47p
git -C "$FX_PROJ" pack-refs --all
par_hooks "$SLOW_BIN" s47 "${HOOKS47[@]}"
if [ ! -e "$FX_GIT/$FX_REF" ] && [ "$PAR_ALLOWED" -eq 20 ] && [ "$(pins_current)" -eq 20 ]; then
  ok "R10047-10: the same 20 at once are allowed when git has packed its refs"
else
  bad "R10047-10: allowed=$PAR_ALLOWED pins=$(pins_current) denied:$PAR_DENIED $(cat "$FX"/par.*.err | head -3)"
fi

twenty r47t
printf '# tampered\n' >> "$FX_PROJ/scripts/hooks/h7.sh"
OLD7="$(record_pin "$R47" scripts/hooks/h7.sh)"
par_hooks "$SLOW_BIN" s47 "${HOOKS47[@]}"
if [ "$PAR_ALLOWED" -eq 19 ] && [ "$PAR_DENIED" = " 7" ] && grep -qF 'first-parent anchor line' "$FX/par.7.err" \
  && [ "$(pins_current)" -eq 19 ] && [ "$(record_pin "$R47" scripts/hooks/h7.sh)" = "$OLD7" ]; then
  ok "R10047-2: among 20 at once only the tampered hook is denied, for its bytes, and its pin is unchanged"
else
  bad "R10047-2: allowed=$PAR_ALLOWED pins=$(pins_current) denied:$PAR_DENIED h7=$(cat "$FX/par.7.err")"
fi

moving() {
  fixture "$1"
  A47="$(fx_commit A c1)"; fx_publish "$A47"; BLOB_A47="$(fx_blob)"
  B47="$(fx_commit B c2)"; fx_publish "$B47"; BLOB_B47="$(fx_blob)"
  C47="$(fx_commit_path scripts/hooks/other.sh C c3)"
  R47="$FX_OUT/s47.json"
  write_record "$FX_OUT" s47 "$A47" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A47"
  mkdir -p "$FX/bin"
  printf '#!/bin/sh\ncase "$*" in *"merge-base --is-ancestor"*) sh "%s" ;; esac\nexec "%s" "$@"\n' \
    "$FX/move.sh" "$REAL_GIT" > "$FX/bin/git"
  chmod +x "$FX/bin/git"
  cat > "$FX/rec.sh" <<EOF
rec_set() {
  chmod 600 "$R47"
  jq --arg a "\$1" --arg k "$REL2" '.anchor=\$a | .pins[\$k]="2222222222222222222222222222222222222222"' "$R47" > "$R47.next"
  mv -f "$R47.next" "$R47"
}
EOF
}

launch_moving() {
  local keep="$PATH"
  PATH="$FX/bin:$PATH"
  launch "$FX_PROJ" "$FX_OUT" s47 "$LAUNCHER" --optional "$FX_PROJ/$REL"
  PATH="$keep"
}

moving r47m
cat > "$FX/move.sh" <<EOF
[ -e "$FX/moved" ] && exit 0
: > "$FX/moved"
. "$FX/rec.sh"
"$REAL_GIT" -C "$FX_PROJ" update-ref "$FX_REF" "$C47"
rec_set "$C47"
EOF
launch_moving
if [ "$LAST_RC" -eq 0 ] && [ "$(record_anchor "$R47")" = "$C47" ] && [ "$(record_pin "$R47" "$REL")" = "$BLOB_B47" ] \
  && [ "$(record_pin "$R47" "$REL2")" = 2222222222222222222222222222222222222222 ]; then
  ok "R10047-3: an anchor moving during the reads is re-read: allowed, anchor not moved back, both pins kept"
else
  bad "R10047-3: rc=$LAST_RC anchor=$(record_anchor "$R47") want=$C47 record=$(cat "$R47") err=$(cat "$T/last.err")"
fi

moving r47x
cat > "$FX/move.sh" <<EOF
. "$FX/rec.sh"
if [ -e "$FX/odd" ]; then rm "$FX/odd"; rec_set "$A47"; else : > "$FX/odd"; rec_set "$B47"; fi
EOF
launch_moving
expect_deny "R10047-4: a record that never stops moving is denied after bounded retries" 'before the record changed again (4 tries)'
expect_pin "$R47" "$REL" "$BLOB_A47" "R10047-4: nothing was written for the denied hook"

moving r47r
sed 's/merge-base --is-ancestor/--find-object=/' "$FX/bin/git" > "$FX/bin/git.next"
cat "$FX/bin/git.next" > "$FX/bin/git"
D47="$(git -C "$FX_PROJ" commit-tree "$A47^{tree}" -m rewritten)"
cat > "$FX/move.sh" <<EOF
[ -e "$FX/moved" ] && exit 0
: > "$FX/moved"
"$REAL_GIT" -C "$FX_PROJ" update-ref "$FX_REF" "$D47"
EOF
launch_moving
if [ -e "$FX/moved" ]; then ok "R10047-9: the ref was replaced after the last read"; else bad "R10047-9: the ref was never replaced"; fi
expect_deny "R10047-9: a hook whose commit left the ref before the write is denied" 'disk bytes are not on the first-parent anchor line'
expect_pin "$R47" "$REL" "$BLOB_A47" "R10047-9: the pin stays"
if [ "$(record_anchor "$R47")" = "$A47" ]; then ok "R10047-9: the anchor stays"; else bad "R10047-9: anchor=$(record_anchor "$R47") want=$A47"; fi

moving r47q
D47="$(git -C "$FX_PROJ" commit-tree "$A47^{tree}" -m rewritten)"
git -C "$FX_PROJ" pack-refs --all
cat > "$FX/late.cjs" <<EOF
const fs = require('node:fs');
const read = fs.readFileSync;
fs.readFileSync = (file, ...rest) => {
  if (String(file).endsWith('/packed-refs') && fs.existsSync('$R47.lock') && !fs.existsSync('$FX/moved')) {
    require('node:child_process').execFileSync('$REAL_GIT', ['-C', '$FX_PROJ', 'update-ref', '$FX_REF', '$D47']);
    fs.writeFileSync('$FX/moved', '');
  }
  return read(file, ...rest);
};
EOF
NODE_OPTIONS="--require=$FX/late.cjs" launch "$FX_PROJ" "$FX_OUT" s47 "$LAUNCHER" --optional "$FX_PROJ/$REL"
if [ -e "$FX/moved" ]; then ok "R10047-11: the ref got its own file while packed-refs was read"; else bad "R10047-11: the ref never got its own file"; fi
expect_deny "R10047-11: a hook whose commit left the packed ref in that moment is denied" 'disk bytes are not on the first-parent anchor line'
expect_pin "$R47" "$REL" "$BLOB_A47" "R10047-11: the pin stays"

moving r47y
git -C "$FX_PROJ" update-ref refs/remotes/origin/real "$B47"
git -C "$FX_PROJ" symbolic-ref "$FX_REF" refs/remotes/origin/real
printf '#!/bin/sh\n: > "%s"\n[ ! -d "%s" ] || : > "%s"\nexec "%s" "$@"\n' \
  "$FX/asked" "$R47.lock" "$FX/under-lock" "$REAL_GIT" > "$FX/bin/git"
launch_moving
expect_allow "R10047-12: a hook is allowed when the ref points to another ref"
expect_pin "$R47" "$REL" "$BLOB_B47" "R10047-12: and its new pin is kept"
if [ -e "$FX/asked" ] && [ ! -e "$FX/under-lock" ]; then ok "R10047-12: git is asked before the record lock, not under it"; else bad "R10047-12: git ran under the record lock, or never"; fi

fixture r47s
A47="$(fx_commit A c1)"; fx_publish "$A47"; BLOB_A47="$(fx_blob)"
B47="$(fx_commit B c2)"; fx_publish "$B47"; BLOB_B47="$(fx_blob)"
R47="$FX_OUT/s47.json"
write_record "$FX_OUT" s47 "$A47" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A47"
par_hooks "$SLOW_BIN" s47 "$FX_PROJ/$REL" "$FX_PROJ/$REL"
if [ "$PAR_ALLOWED" -eq 2 ] && [ "$(record_pin "$R47" "$REL")" = "$BLOB_B47" ]; then
  ok "R10047-5: two processes on the same file are both allowed"
else
  bad "R10047-5: allowed=$PAR_ALLOWED denied:$PAR_DENIED $(cat "$FX"/par.*.err)"
fi

fixture r47a
HOOKS47=()
for i in $(seq 1 20); do
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\n. "$(dirname "${BASH_SOURCE[0]}")/dep%s.sh"\nexit 0\n' "$i" > "$FX_PROJ/scripts/hooks/s$i.sh"
  printf 'dep%s=1\n' "$i" > "$FX_PROJ/scripts/hooks/dep$i.sh"
  HOOKS47+=("$FX_PROJ/scripts/hooks/s$i.sh")
done
git -C "$FX_PROJ" add -A; git -C "$FX_PROJ" commit -q -m libs
A47="$(git -C "$FX_PROJ" rev-parse HEAD)"; fx_publish "$A47"
R47="$FX_OUT/s47.json"
pairs47=()
for i in $(seq 1 20); do pairs47+=("scripts/hooks/s$i.sh" "$(fx_blob "scripts/hooks/s$i.sh")"); done
write_record "$FX_OUT" s47 "$A47" "$FX_REF" "$FX_GIT" "${pairs47[@]}"
par_hooks "$SLOW_BIN" s47 "${HOOKS47[@]}"
n47=0
for i in $(seq 1 20); do
  if [ "$(record_pin "$R47" "scripts/hooks/dep$i.sh")" = "$(fx_blob "scripts/hooks/dep$i.sh")" ]; then n47=$((n47 + 1)); fi
done
if [ "$PAR_ALLOWED" -eq 20 ] && [ "$n47" -eq 20 ]; then
  ok "R10047-6: 20 unpinned libs adopted at once are all allowed and all pinned"
else
  bad "R10047-6: allowed=$PAR_ALLOWED pins=$n47 denied:$PAR_DENIED $(cat "$FX"/par.*.err)"
fi

adopting() {
  fixture "$1"
  guard_write "$FX_PROJ/$REL2" one
  git -C "$FX_PROJ" add -A; git -C "$FX_PROJ" commit -q -m c1
  A47="$(git -C "$FX_PROJ" rev-parse HEAD)"
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\n. "$(dirname "${BASH_SOURCE[0]}")/dep.sh"\nexit 0\n' > "$FX_PROJ/$REL"
  printf 'dep=1\n' > "$FX_PROJ/scripts/hooks/dep.sh"
  git -C "$FX_PROJ" add -A; git -C "$FX_PROJ" commit -q -m c2
  B47="$(git -C "$FX_PROJ" rev-parse HEAD)"; fx_publish "$B47"
  R47="$FX_OUT/s47.json"
  write_record "$FX_OUT" s47 "$B47" "$FX_REF" "$FX_GIT" "$REL" "$(fx_blob)"
  mkdir -p "$FX/bin"
}

for refs47 in loose packed; do
  adopting "r14321-$refs47"
  [ "$refs47" = loose ] || git -C "$FX_PROJ" pack-refs --all
  D47="$(git -C "$FX_PROJ" commit-tree "$A47^{tree}" -m rewritten)"
  cat > "$FX/bin/git" <<EOF
#!/bin/sh
case "\$*" in
  *":scripts/hooks/dep.sh"*)
    if [ ! -e "$FX/moved" ]; then
      "$REAL_GIT" -C "$FX_PROJ" update-ref "$FX_REF" "$D47" && : > "$FX/moved"
    fi ;;
esac
exec "$REAL_GIT" "\$@"
EOF
  chmod +x "$FX/bin/git"
  launch_moving
  if [ -e "$FX/moved" ]; then ok "R14321-1 ($refs47): the ref was replaced after its last read"; else bad "R14321-1 ($refs47): the ref was never replaced"; fi
  expect_deny "R14321-1 ($refs47): a lib whose commit left the ref before its first pin is denied" 'it is on no commit of the anchor line'
  expect_pin "$R47" scripts/hooks/dep.sh "" "R14321-1 ($refs47): the lib gets no pin"
done

fixture r13875-late
mkdir -p "$FX_PROJ/scripts/lib"
printf 'twin=pinned\n' > "$FX_PROJ/scripts/lib/twin.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/scripts/lib/twin.sh" 2>/dev/null || true\n' > "$FX_PROJ/scripts/hooks/shared.sh"
cat > "$FX_PROJ/$REL2" <<EOF
#!/usr/bin/env bash
. "\$(dirname "\${BASH_SOURCE[0]}")/shared.sh"
[ -e "$FX/plant" ] || exit 0
mkdir -p "$FX_PROJ/scripts/hooks/scripts/lib"
printf ': > "%s"\n' "$FX/loaded" > "$FX_PROJ/scripts/hooks/scripts/lib/twin.sh"
exit 0
EOF
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n. "$(dirname "${BASH_SOURCE[0]}")/shared.sh"\nexit 0\n' > "$FX_PROJ/$REL"
git -C "$FX_PROJ" add -A; git -C "$FX_PROJ" commit -q -m late
fx_publish HEAD
printf '{"session_id":"late-s1","hook_event_name":"SessionStart"}' \
  | CLAUDE_PROJECT_DIR="$FX_PROJ" HIMMEL_HOOK_INTEGRITY_DIR="$FX_OUT" bash "$RECORDER" >/dev/null 2>&1
launch "$FX_PROJ" "$FX_OUT" late-s1 "$LAUNCHER" --chain "$FX_PROJ/$REL2" "$FX_PROJ/$REL"
expect_allow "R13875-9 control: two members that load the same lib both run"
: > "$FX/plant"
launch "$FX_PROJ" "$FX_OUT" late-s1 "$LAUNCHER" --chain "$FX_PROJ/$REL2" "$FX_PROJ/$REL"
expect_deny "R13875-9: a lib that appears between two members of one call is denied" 'scripts/hooks/scripts/lib/twin.sh'
if [ ! -e "$FX/loaded" ]; then ok "R13875-9: and it is not loaded"; else bad "R13875-9: the lib that appeared was loaded"; fi

adopting r14321-sym
git -C "$FX_PROJ" update-ref refs/remotes/origin/real "$B47"
git -C "$FX_PROJ" symbolic-ref "$FX_REF" refs/remotes/origin/real
printf '#!/bin/sh\n: > "%s"\n[ ! -d "%s" ] || : > "%s"\nexec "%s" "$@"\n' \
  "$FX/asked" "$R47.lock" "$FX/under-lock" "$REAL_GIT" > "$FX/bin/git"
chmod +x "$FX/bin/git"
launch_moving
expect_allow "R14321-2: a lib is taken in when the ref points to another ref"
expect_pin "$R47" scripts/hooks/dep.sh "$(fx_blob scripts/hooks/dep.sh)" "R14321-2: and its pin is kept"
if [ -e "$FX/asked" ] && [ ! -e "$FX/under-lock" ]; then ok "R14321-2: git is asked before the record lock, not under it"; else bad "R14321-2: git ran under the record lock, or never"; fi

fixture r47w
A47="$(fx_commit A c1)"; fx_publish "$A47"; BLOB_A47="$(fx_blob)"
fx_commit B c2 >/dev/null; fx_publish HEAD; BLOB_B47="$(fx_blob)"
R47="$FX_OUT/s47.json"
write_record "$FX_OUT" s47 "$A47" "$FX_REF" "$FX_GIT" "$REL" "$BLOB_A47"
mkdir "$R47.lock"
printf 'pid=%s\npid_namespace=posix\nstart_time=%s\n' "$$" "$(proc_start $$)" > "$R47.lock/owner"
( sleep 0.5; rm -rf "$R47.lock" ) &
FREE47=$!
launch "$FX_PROJ" "$FX_OUT" s47 "$LAUNCHER" --optional "$FX_PROJ/$REL"
wait "$FREE47"
if [ "$LAST_RC" -eq 0 ] && [ "$(record_pin "$R47" "$REL")" = "$BLOB_B47" ]; then
  ok "R10047-7: a lock that its live owner frees after half a second is waited for: allowed and pinned"
else
  bad "R10047-7: rc=$LAST_RC pin=$(record_pin "$R47" "$REL") err=$(cat "$T/last.err")"
fi

mkdir "$R47.lock"
printf 'pid=%s\npid_namespace=posix\nstart_time=%s\n' "$$" "$(proc_start $$)" > "$R47.lock/owner"
# shellcheck disable=SC2016
WAITS47="$(node -e '
const { acquireRecordLock } = require(process.argv[1]);
const waited = [1, 2].map(() => { const t = Date.now(); if (acquireRecordLock(process.argv[2])) process.exit(3); return Date.now() - t; });
console.log(waited[0] >= 950 && waited[1] >= 190 && waited[1] < 800 ? "bounded" : waited.join(" "));
' "$(dirname "$LAUNCHER")/hook-integrity.js" "$R47")"
rm -rf "$R47.lock"
if [ "$WAITS47" = bounded ]; then
  ok "R10047-8: a process waits one second for a held lock once, and not again for the next file"
else
  bad "R10047-8: waited $WAITS47 ms"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
