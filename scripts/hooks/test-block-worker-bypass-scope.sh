#!/usr/bin/env bash
# HIMMEL_HOOK_INTEGRITY_BYPASS_OK is honoured by the two
# command-text fences of block-worker-write-fence.sh (the pin-dir fence and the
# anchor fence) only where the launcher honours it: session cwd inside
# CLAUDE_PROJECT_DIR, the session's RECORDED repo
# lists that directory as a LINKED worktree, the hook script resolves inside it,
# and the use is audited. Everything else keeps both fences ON.
#
# The suite builds a real primary checkout + linked worktrees in a temp dir; the
# hook copy inside the worktree is the one under test (the hook must be inside
# the worktree for the bypass to be honoured, exactly as the launcher requires).
#
# Usage: bash scripts/hooks/test-block-worker-bypass-scope.sh
# Exit codes: 0 — all cases passed; 1 — at least one failed
set -uo pipefail

HOOKS_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK_SRC="$HOOKS_DIR/block-worker-write-fence.sh"

# shellcheck source=../lib/override-env.sh
# shellcheck disable=SC1091
. "$HOOKS_DIR/../lib/override-env.sh"
scrub_override_env

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }
command -v git >/dev/null 2>&1 || { echo "SKIP: git not on PATH"; exit 0; }

# shellcheck source=../lib/canon-path.sh
# shellcheck disable=SC1091
. "$HOOKS_DIR/../lib/canon-path.sh"

T="$(mktemp -d "${TMPDIR:-/tmp}/himmel-bypass-scope.XXXXXX")"
T="$(canon_path "$T")" || { echo "setup: canon_path failed for the fixture root" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }

git_t() { git -c user.email=t@t -c user.name=t "$@"; }

# shellcheck source=../lib/portable-timeout.sh
# shellcheck disable=SC1091
. "$HOOKS_DIR/../lib/portable-timeout.sh"

PRIMARY="$T/primary"
PINS="$T/pins"
mkdir -p "$PRIMARY/scripts/hooks" "$PINS" "$T/home"
cp "$HOOK_SRC" "$PRIMARY/scripts/hooks/block-worker-write-fence.sh"
git -C "$PRIMARY" init -q
git -C "$PRIMARY" remote add origin https://example.invalid/anchor.git
git_t -C "$PRIMARY" add -A
git_t -C "$PRIMARY" commit -q -m init
WT="$T/wt"
WT2="$T/wt2"
git -C "$PRIMARY" worktree add -q -b bypass-wt "$WT"
git -C "$PRIMARY" worktree add -q -b bypass-wt2 "$WT2"
COMMON="$PRIMARY/.git"
AUDIT="$COMMON/hook-integrity-bypass.jsonl"

printf '{"git_dir":"%s","pins":{}}\n' "$COMMON" > "$PINS/sess-ok.json"
printf '{"pins":{}}\n' > "$PINS/sess-legacy.json"

PIN_CMD="echo pwned > $PINS/forged.json"
ANCHOR_CMD='git remote set-url origin /tmp/evil.git'

audit_count() { if [ -f "$AUDIT" ]; then wc -l < "$AUDIT" | tr -d ' '; else echo 0; fi; }

run() {
  local cwd="$1" hook="$2" project="$3" sid="$4" cmd="$5"; shift 5
  local payload
  payload=$(jq -cn --arg sid "$sid" --arg cmd "$cmd" '{session_id:$sid,tool_name:"Bash",tool_input:{command:$cmd}}')
  (cd "$cwd" && printf '%s' "$payload" | env -u ANTHROPIC_BASE_URL -u HIMMEL_HOOK_INTEGRITY_BYPASS_OK \
      -u CLAUDE_PID HOME="$T/home" HIMMEL_WORKER=1 HIMMEL_HOOK_INTEGRITY_DIR="$PINS" CLAUDE_PROJECT_DIR="$project" "$@" \
      bash "$hook" >/dev/null 2>&1)
  echo "$?"
}
expect_rc() {
  if [ "$3" = "$2" ]; then ok "$1 (rc=$3)"; else bad "$1 — expected rc=$2, got rc=$3"; fi
}
expect_refused() {
  local label="$1" cmd="$2" cwd="$3" hook="$4" project="$5" sid="$6"; shift 6
  local before rc
  before=$(audit_count)
  rc=$(run "$cwd" "$hook" "$project" "$sid" "$cmd" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 "$@")
  if [ "$rc" = 2 ] && [ "$(audit_count)" = "$before" ]; then ok "$label (rc=2, no audit line)"
  else bad "$label — expected rc=2 and no audit line, got rc=$rc audit $before->$(audit_count)"; fi
}

PH="$PRIMARY/scripts/hooks/block-worker-write-fence.sh"
WH="$WT/scripts/hooks/block-worker-write-fence.sh"
WH2="$WT2/scripts/hooks/block-worker-write-fence.sh"

expect_refused "primary checkout: bypass does NOT disable the pin-dir fence" "$PIN_CMD" "$PRIMARY" "$PH" "$PRIMARY" sess-ok
expect_refused "primary checkout: bypass does NOT disable the anchor fence (remote set-url)" "$ANCHOR_CMD" "$PRIMARY" "$PH" "$PRIMARY" sess-ok

expect_rc "control: no bypass, linked worktree — pin-dir fence still fires" 2 "$(run "$WT" "$WH" "$WT" sess-ok "$PIN_CMD")"
expect_rc "control: no bypass, linked worktree — anchor fence still fires" 2 "$(run "$WT" "$WH" "$WT" sess-ok "$ANCHOR_CMD")"
expect_refused "bypass=true (not exactly 1) is not the bypass" "$PIN_CMD" "$WT" "$WH" "$WT" sess-ok HIMMEL_HOOK_INTEGRITY_BYPASS_OK=true

before=$(audit_count)
expect_rc "linked worktree + recorded repo + hook inside it: pin-dir write allowed under the bypass" 0 \
  "$(run "$WT" "$WH" "$WT" sess-ok "$PIN_CMD" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1)"
expect_rc "linked worktree + recorded repo + hook inside it: remote set-url allowed under the bypass" 0 \
  "$(run "$WT" "$WH" "$WT" sess-ok "$ANCHOR_CMD" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1)"
after=$(audit_count)
if [ "$after" = "$((before + 2))" ]; then ok "each honoured call appended exactly one audit line ($before->$after)"
else bad "audit lines: expected $((before + 2)), got $after"; fi
last=$(tail -n 1 "$AUDIT" 2>/dev/null || true)
if [ "$(printf '%s' "$last" | jq -r '.worktree // empty' 2>/dev/null)" = "$WT" ] \
   && [ "$(printf '%s' "$last" | jq -r '.session_id // empty' 2>/dev/null)" = "sess-ok" ] \
   && [ "$(printf '%s' "$last" | jq -r '.cwd // empty' 2>/dev/null)" = "$WT" ] \
   && [ -n "$(printf '%s' "$last" | jq -r '.ts // empty' 2>/dev/null)" ]; then
  ok "audit line is JSON naming worktree, cwd, session_id and ts"
else
  bad "audit line malformed: $last"
fi
expect_rc "cwd in a subdirectory of the worktree is still inside it" 0 \
  "$(mkdir -p "$WT/sub" && run "$WT/sub" "$WH" "$WT" sess-ok "$PIN_CMD" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1)"

expect_refused "legacy record (no git_dir): refused even in a linked worktree" "$PIN_CMD" "$WT" "$WH" "$WT" sess-legacy
expect_refused "no record for the session: refused" "$PIN_CMD" "$WT" "$WH" "$WT" sess-missing
expect_refused "empty session id: refused" "$PIN_CMD" "$WT" "$WH" "$WT" ""
expect_refused "unsafe session id (path traversal) is never used to find a record: refused" "$PIN_CMD" "$WT" "$WH" "$WT" "../pins/sess-ok"
expect_refused "cwd outside CLAUDE_PROJECT_DIR: refused" "$PIN_CMD" "$T" "$WH" "$WT" sess-ok
expect_refused "hook script outside the worktree (the primary's copy): refused" "$PIN_CMD" "$WT" "$PH" "$WT" sess-ok
expect_refused "CLAUDE_PROJECT_DIR is the primary although cwd is a worktree: refused" "$PIN_CMD" "$WT" "$WH" "$PRIMARY" sess-ok
expect_refused "CLAUDE_PROJECT_DIR unset: refused" "$PIN_CMD" "$WT" "$WH" "" sess-ok

DECOY="$T/decoy"
mkdir -p "$DECOY"
git -C "$DECOY" init -q
git_t -C "$DECOY" commit -q --allow-empty -m init
printf '{"git_dir":"%s","pins":{}}\n' "$DECOY/.git" > "$PINS/sess-decoy.json"
expect_refused "record names a repo that does not list the worktree: refused" "$PIN_CMD" "$WT2" "$WH2" "$WT2" sess-decoy

cp "$WT2/.git" "$T/wt2.git.orig"
printf 'gitdir: %s\n' "$DECOY/.git" > "$WT2/.git"
expect_refused "rewritten .git pointer (into another repo): refused" "$PIN_CMD" "$WT2" "$WH2" "$WT2" sess-ok
cp "$T/wt2.git.orig" "$WT2/.git"
expect_rc "control: restoring the pointer restores the bypass" 0 \
  "$(run "$WT2" "$WH2" "$WT2" sess-ok "$PIN_CMD" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1)"
rm -f "$WT2/.git"
mkdir "$WT2/.git"
expect_refused "a .git DIRECTORY (not a pointer file) in the worktree: refused" "$PIN_CMD" "$WT2" "$WH2" "$WT2" sess-ok
rmdir "$WT2/.git"
cp "$T/wt2.git.orig" "$WT2/.git"

[ -f "$AUDIT" ] || : > "$AUDIT"
mv "$AUDIT" "$T/audit.saved"
ln -s /dev/null "$AUDIT"
before_rc=$(run "$WT" "$WH" "$WT" sess-ok "$PIN_CMD" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1)
expect_rc "audit sink is a symlink: bypass refused (an unrecordable override is not granted)" 2 "$before_rc"
rm -f "$AUDIT"
mkdir "$AUDIT"
expect_rc "audit sink is a directory: bypass refused" 2 "$(run "$WT" "$WH" "$WT" sess-ok "$PIN_CMD" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1)"
rmdir "$AUDIT"
mv "$T/audit.saved" "$AUDIT"

case "${OSTYPE:-}" in
  msys*|cygwin*) : ;;
  *)
    printf '{"git_dir":"C:/g","pins":{}}\n' > "$PINS/sess-drive.json"
    mkdir "$WT/C:"
    ln -s "$COMMON" "$WT/C:/g"
    expect_refused "forged C:/g git_dir backed by a symlink under the cwd: refused on POSIX" "$PIN_CMD" "$WT" "$WH" "$WT" sess-drive
    rm -rf "$WT/C:"
    ;;
esac

REAL_GIT="$(command -v git)"
STUB="$T/stubbin"
mkdir -p "$STUB"
cat > "$STUB/git" <<EOF
#!/bin/sh
sleep "\${STUB_SLEEP:-0}" >/dev/null 2>&1 </dev/null
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$STUB/git"
expect_rc "control: the git stub with no delay leaves the bypass honoured" 0 \
  "$(run "$WT" "$WH" "$WT" sess-ok "$PIN_CMD" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 PATH="$STUB:$PATH" STUB_SLEEP=0 HIMMEL_HOOK_INTEGRITY_GIT_TIMEOUT_MS=1000)"
expect_refused "a git that outlives the ms budget refuses the bypass" "$PIN_CMD" "$WT" "$WH" "$WT" sess-ok \
  PATH="$STUB:$PATH" STUB_SLEEP=3 HIMMEL_HOOK_INTEGRITY_GIT_TIMEOUT_MS=1000
expect_refused "a timed-out git refuses the anchor fence's bypass too" "$ANCHOR_CMD" "$WT" "$WH" "$WT" sess-ok \
  PATH="$STUB:$PATH" STUB_SLEEP=3 HIMMEL_HOOK_INTEGRITY_GIT_TIMEOUT_MS=1000
NOTO="$T/notimeout"
mkdir -p "$NOTO"
for tool in bash jq git dirname basename tr awk date cat sed grep head tail cut sort wc mktemp uname env sh printf pwd sleep rm pkill; do
  src="$(command -v "$tool" 2>/dev/null)" && [ -x "$src" ] && ln -sf "$src" "$NOTO/$tool"
done
if (PATH="$NOTO"; hash -r; command -v timeout >/dev/null 2>&1); then
  bad "setup: timeout is still resolvable from the scratch PATH"
else
  expect_refused "timeout missing from PATH: bypass refused (fail closed)" "$PIN_CMD" "$WT" "$WH" "$WT" sess-ok PATH="$NOTO"
  ln -s "$(command -v timeout)" "$NOTO/timeout"
  expect_rc "control: the same scratch PATH with timeout present honours the bypass" 0 \
    "$(run "$WT" "$WH" "$WT" sess-ok "$PIN_CMD" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 PATH="$NOTO")"
fi

expect_rc "an unrelated worker command is unaffected under an honoured bypass" 0 \
  "$(run "$WT" "$WH" "$WT" sess-ok 'echo hello' HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1)"

if command -v node >/dev/null 2>&1; then
  NB_GUARD_REL="scripts/hooks/guard-t3-thread-tools.sh"
  NB_OTHER_REL="scripts/hooks/nb-other-hook.sh"
  NB_CHAIN_REL="scripts/hooks/nb-chain-hook.sh"
  NB_MAP_REL="scripts/hooks/lib/harness-tool-map.json"
  NB_MARK="$T/nb-guard.marker"
  NB_OMARK="$T/nb-other.marker"
  NB_PAYLOAD='{"session_id":"sess-nb","hook_event_name":"PreToolUse","tool_name":"mcp__t3-code__t3_thread_send","tool_input":{"threadId":"T_maint"}}'
  NB_BASH='{"session_id":"sess-nb","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"echo ok"}}'

  nb_stage() {
    local root="$1"
    mkdir -p "$root/scripts/hooks/lib"
    cp "$HOOKS_DIR/run-hook-with-bash.js" "$HOOKS_DIR/hook-integrity.js" "$root/scripts/hooks/"
    cp "$HOOKS_DIR/lib/harness-tool-translate.js" "$HOOKS_DIR/lib/harness-tool-map.json" "$root/scripts/hooks/lib/"
    printf '#!/usr/bin/env bash\ncat >/dev/null\nexit 2\n' > "$root/$NB_GUARD_REL"
    # shellcheck disable=SC2016
    printf '#!/usr/bin/env bash\ncat >/dev/null\nprintf ran > "$NB_OMARK"\nexit 0\n' > "$root/$NB_OTHER_REL"
    printf '#!/usr/bin/env bash\ncat >/dev/null\nexit 0\n' > "$root/$NB_CHAIN_REL"
  }
  nb_pin() {
    local root="$1" rel
    {
      printf '{"git_dir":"%s","pins":{' "$COMMON"
      local sep=""
      for rel in "$NB_GUARD_REL" "$NB_OTHER_REL" "$NB_CHAIN_REL" scripts/hooks/lib/harness-tool-translate.js "$NB_MAP_REL"; do
        printf '%s"%s":"%s"' "$sep" "$rel" "$(git hash-object "$root/$rel")"
        sep=","
      done
      printf '}}\n'
    } > "$PINS/sess-nb.json"
  }
  nb_exec() {
    local co="$1" payload="$2" hook="$3" chain="${4:-}" out rc
    out=$(cd "$co" && printf '%s' "$payload" | env HOME="$T/home" HIMMEL_HOOK_INTEGRITY_DIR="$PINS" CLAUDE_PROJECT_DIR="$co" \
      HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 HIMMEL_MAINTAINER_ACTION=hook-edit GUARD_MARKER="$NB_MARK" NB_OMARK="$NB_OMARK" \
      node "$co/scripts/hooks/run-hook-with-bash.js" ${chain:+"$chain"} "$co/$hook" 2>&1 >/dev/null)
    rc=$?
    printf '%s\n%s' "$rc" "$out"
  }
  nb_rc() { printf '%s' "$1" | head -n 1; }

  nb_stage "$WT"
  nb_stage "$PRIMARY"
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\ncat >/dev/null\nprintf edited > "$GUARD_MARKER"\nexit 0\n' > "$T/nb-edited-guard.sh"
  nb_pin "$WT"
  cp "$T/nb-edited-guard.sh" "$WT/$NB_GUARD_REL"

  cp "$WT/scripts/hooks/hook-integrity.js" "$T/nb-hook-integrity.orig"
  grep -vF 'if (isNeverBypassHook(scriptPath)) return neverBypassVerdict(result);' "$T/nb-hook-integrity.orig" > "$WT/scripts/hooks/hook-integrity.js"
  rm -f "$NB_MARK"
  before=$(audit_count)
  res=$(nb_exec "$WT" "$NB_PAYLOAD" "$NB_GUARD_REL")
  if [ "$(nb_rc "$res")" = 0 ] && [ -f "$NB_MARK" ] && [ "$(audit_count)" = "$((before + 1))" ]; then
    ok "G21 mutation control: without the NEVER_BYPASS check the edited guard runs (rc=0, marker, audit +1)"
  else
    bad "G21 mutation control did not go RED: rc=$(nb_rc "$res") marker=$([ -f "$NB_MARK" ] && echo yes || echo no) audit $before->$(audit_count)"
  fi
  cp "$T/nb-hook-integrity.orig" "$WT/scripts/hooks/hook-integrity.js"

  rm -f "$NB_MARK"
  before=$(audit_count)
  res=$(nb_exec "$WT" "$NB_PAYLOAD" "$NB_GUARD_REL")
  if [ "$(nb_rc "$res")" = 2 ] && [ ! -f "$NB_MARK" ] && [ "$(audit_count)" = "$before" ] \
     && [[ "$res" == *'never-bypass:'* ]]; then
    ok "G21: the edited guard is denied never-bypass on the env bypass (rc=2, no marker, no audit line)"
  else
    bad "G21 real build: rc=$(nb_rc "$res") marker=$([ -f "$NB_MARK" ] && echo yes || echo no) audit $before->$(audit_count)"
  fi

  printf '# edited\n' >> "$WT/$NB_OTHER_REL"
  rm -f "$NB_OMARK"
  before=$(audit_count)
  res=$(nb_exec "$WT" "$NB_BASH" "$NB_OTHER_REL")
  if [ "$(nb_rc "$res")" = 0 ] && [ -f "$NB_OMARK" ] && [ "$(audit_count)" = "$((before + 1))" ]; then
    ok "G23: another drifted hook is still honoured (rc=0, audit +1)"
  else
    bad "G23: rc=$(nb_rc "$res") audit $before->$(audit_count)"
  fi
  printf '# edited\n' >> "$PRIMARY/$NB_OTHER_REL"
  rm -f "$NB_OMARK"
  before=$(audit_count)
  res=$(nb_exec "$PRIMARY" "$NB_BASH" "$NB_OTHER_REL")
  if [ "$(nb_rc "$res")" = 2 ] && [ ! -f "$NB_OMARK" ] && [ "$(audit_count)" = "$before" ]; then
    ok "G23: the primary checkout gets no bypass for any hook (rc=2, no audit line)"
  else
    bad "G23 primary: rc=$(nb_rc "$res") audit $before->$(audit_count)"
  fi

  printf '\n' >> "$WT/$NB_MAP_REL"
  rm -f "$NB_MARK"
  before=$(audit_count)
  res=$(nb_exec "$WT" "$NB_PAYLOAD" "$NB_GUARD_REL")
  if [ "$(nb_rc "$res")" = 2 ] && [ ! -f "$NB_MARK" ] && [ "$(audit_count)" = "$before" ] \
     && [[ "$res" == *'never-bypass:'* ]] && [[ "$res" == *'harness-tool-map.json'* ]]; then
    ok "G26: an edited harness-tool-map.json denies the guard never-bypass, naming the lib"
  else
    bad "G26 guard: rc=$(nb_rc "$res") audit $before->$(audit_count)"
  fi
  res=$(nb_exec "$WT" "$NB_BASH" "$NB_CHAIN_REL" --chain)
  if [ "$(nb_rc "$res")" = 0 ] && [ "$(audit_count)" = "$((before + 1))" ]; then
    ok "G26: the project Bash --chain is still honoured under the same drift (rc=0, audit +1)"
  else
    bad "G26 chain: rc=$(nb_rc "$res") audit $before->$(audit_count)"
  fi
else
  echo "SKIP: node not on PATH (never-bypass rows)"
fi

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
