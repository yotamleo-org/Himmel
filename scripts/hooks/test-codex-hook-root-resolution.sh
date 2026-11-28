#!/usr/bin/env bash
# Regression test: every command in .codex/hooks.json finds its launcher
# (.codex/run-hook.sh) from the git root of the folder the session runs in.
#
# Codex runs a hook command in the session's working directory. A command that
# starts with the relative path `.codex/run-hook.sh` is "not found" from a
# subfolder, Codex counts that as a failed hook and lets the tool call run, so
# every guard is silently off. Each command now asks git for the top of the
# checkout it is in and runs that checkout's launcher; with no launcher to be
# found, a command with no --lifecycle marker blocks (static JSON, rc 0) and one
# with --lifecycle reports a hook failure (stderr, rc 1).
#
# The commands are read from the real .codex/hooks.json, never typed here, and run
# the way Codex can run them: `<shell> -c` for bash, zsh, sh and dash (the common
# path) and `<shell> -lc` for bash, zsh and fish (the $SHELL fallback path), each
# that is installed. A missing shell is a NOTE, never a pass; bash -c and sh -c
# must be present.
#
# Rows (R = RED on a relative-path command, C = control that passes either way):
#   R1  block form from the repo's scripts/jira reaches the repo's guard
#   R2  block form from the worktree's scripts/jira reaches the worktree's guard
#   R3  block form outside any repo prints exactly the fallback block JSON, rc 0
#   R4  failure form outside any repo: rc != 0, empty stdout, fallback on stderr
#   R5  shape of every command in the real file (count read from the file)
#   R6  the real Read|Grep command from a nested folder denies a Read of .env
#   R7  failure form from the repo's scripts/jira reaches the guard (SessionEnd)
#   C1  block form from the repo top      C2  from the worktree top
#   C3  the real Read|Grep command from the checkout top allows a harmless file
#
# Hermetic: HOME and XDG_CONFIG_HOME are a temp folder; ZDOTDIR, BASH_ENV, ENV,
# every GIT_* location variable, CLAUDE_PROJECT_DIR and HIMMEL_CONSOLE_LEG are
# unset for every shell run. bash 3.2-safe.
# The command texts below are single-quoted on purpose: they are shell code that
# Codex runs, not text this script expands.
# shellcheck disable=SC2016
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES

HOOKS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HOOKS_DIR/../.." && pwd)"
HOOKS_JSON="$REPO_ROOT/.codex/hooks.json"

pass=0; fail=0
ok()   { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad()  { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }
note() { printf '  NOTE %s\n' "$1"; }

command -v jq  >/dev/null 2>&1 || { echo "jq not on PATH - required for this test" >&2; exit 1; }
command -v git >/dev/null 2>&1 || { echo "git not on PATH - required for this test" >&2; exit 1; }
[ -f "$HOOKS_JSON" ] || { echo ".codex/hooks.json not found: $HOOKS_JSON" >&2; exit 1; }
command -v bash >/dev/null 2>&1 || { echo "bash not on PATH - required for this test" >&2; exit 1; }
command -v sh   >/dev/null 2>&1 || { echo "sh not on PATH - required for this test" >&2; exit 1; }

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/himmel-root-resolution.XXXXXX")" || { echo "mktemp failed" >&2; exit 1; }
TMP_ROOT="$(cd "$TMP_ROOT" && pwd -P)"
trap 'rm -rf "$TMP_ROOT" 2>/dev/null || true' EXIT
ISO_HOME="$TMP_ROOT/home"; mkdir -p "$ISO_HOME/.config"
OUT_F="$TMP_ROOT/run.out"; ERR_F="$TMP_ROOT/run.err"

FB='himmel: git found no checkout with .codex/run-hook.sh for this folder (not a checkout, git missing, a safe.directory refusal, or GIT_DIR set)'
LOOKUP='r=$(git rev-parse --show-toplevel 2>/dev/null) && [ -f "$r/.codex/run-hook.sh" ] || { '
EXEC='exec bash "$r/.codex/run-hook.sh" "$@"'
BLOCK_JSON='{"decision":"block","reason":"'"$FB"'; fail closed"}'
FAIL_TEXT="$FB; hook did not run"
BLOCK_BODY="$LOOKUP"'printf "%s\n" "{\"decision\":\"block\",\"reason\":\"'"$FB"'; fail closed\"}"; exit 0; }; '"$EXEC"
FAIL_BODY="$LOOKUP"'echo "'"$FB"'; hook did not run" >&2; exit 1; }; '"$EXEC"
form() {
  case "$1" in
    block)   printf "sh -c '%s' run-hook.sh --sandbox %s" "$BLOCK_BODY" "$2" ;;
    failure) printf "sh -c '%s' run-hook.sh --sandbox --lifecycle %s" "$FAIL_BODY" "$2" ;;
  esac
}

event_cmds() { jq -r '.hooks | to_entries[] | .key as $e | .value[] | .hooks[] | "\($e) \(.command)"' "$HOOKS_JSON"; }
read_payload() { jq -cn --arg p "$1" '{hook_event_name:"PreToolUse",tool_name:"Read",tool_input:{file_path:$p}}'; }
cmd_matcher() { jq -r --arg m "$1" '.hooks.PreToolUse[] | select(.matcher == $m) | .hooks[0].command' "$HOOKS_JSON" | head -1; }
cmd_event()   { jq -r --arg e "$1" '.hooks[$e][0].hooks[0].command' "$HOOKS_JSON"; }
swap_chain() { printf '%s probe-guard.sh' "${1% *}"; }

READ_CMD="$(cmd_matcher 'Read|Grep')"
END_CMD="$(cmd_event SessionEnd)"
[ -n "$READ_CMD" ] && [ -n "$END_CMD" ] || { echo "Read|Grep or SessionEnd command missing from $HOOKS_JSON" >&2; exit 1; }
BLOCK_CMD="$(swap_chain "$READ_CMD")"
FAIL_CMD="$(swap_chain "$END_CMD")"

FX="$TMP_ROOT/fx"; WT="$TMP_ROOT/wt"; OUTSIDE="$TMP_ROOT/outside"
mkdir -p "$FX/.codex" "$FX/scripts/hooks" "$FX/scripts/jira" "$OUTSIDE"
cp "$REPO_ROOT/.codex/run-hook.sh" "$REPO_ROOT/.codex/codex-hook-adapter.sh" "$HOOKS_JSON" "$FX/.codex/"
printf '#!/usr/bin/env bash\necho "probe-guard reached (primary)" >&2\nexit 2\n' > "$FX/scripts/hooks/probe-guard.sh"
: > "$FX/scripts/jira/.keep"
fixture_ok=1
{
  git -C "$FX" init -q \
    && git -C "$FX" add -A \
    && git -C "$FX" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -q -m fixture \
    && git -C "$FX" worktree add -q --detach "$WT" HEAD
} >/dev/null 2>&1 || fixture_ok=0
if [ "$fixture_ok" -ne 1 ]; then echo "precondition: could not build the git fixture" >&2; exit 1; fi
printf '#!/usr/bin/env bash\necho "probe-guard reached (worktree)" >&2\nexit 2\n' > "$WT/scripts/hooks/probe-guard.sh"
if git -C "$OUTSIDE" rev-parse --show-toplevel >/dev/null 2>&1; then
  echo "precondition: $OUTSIDE is inside a git repo (TMPDIR under a checkout?)" >&2; exit 1
fi
if [ "$(git -C "$REPO_ROOT" rev-parse --show-toplevel 2>/dev/null)" -ef "$REPO_ROOT" ]; then real_git=1; else real_git=0; fi

PAYLOAD_ENV="$(read_payload "$REPO_ROOT/.env")" || { echo "precondition: could not build the Read payload" >&2; exit 1; }
PAYLOAD_OK="$(read_payload "$REPO_ROOT/.codex/README.md")" || { echo "precondition: could not build the Read payload" >&2; exit 1; }
EV_PRE='{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"x"}}'
EV_END='{"hook_event_name":"SessionEnd"}'

shell_run() {
  local bin="${1%%:*}" flag="${1#*:}"
  ( cd "$2" && printf '%s' "$4" | env -u ZDOTDIR -u BASH_ENV -u ENV -u GIT_DIR -u GIT_WORK_TREE \
      -u GIT_COMMON_DIR -u GIT_INDEX_FILE -u GIT_CEILING_DIRECTORIES -u CLAUDE_PROJECT_DIR \
      -u HIMMEL_CONSOLE_LEG HOME="$ISO_HOME" XDG_CONFIG_HOME="$ISO_HOME/.config" \
      "$bin" "$flag" "$3" >"$OUT_F" 2>"$ERR_F" ); RC=$?
  OUT="$(cat "$OUT_F")"; ERR="$(cat "$ERR_F")"
}
deny_reason_has() {
  printf '%s' "$OUT" | jq -e --arg t "$1" \
    '(.hookSpecificOutput.permissionDecisionReason // .reason // "") | contains($t)' >/dev/null 2>&1
}

RUNNERS="bash:-c zsh:-c sh:-c dash:-c bash:-lc zsh:-lc fish:-lc"
AVAILABLE=""
for rn in $RUNNERS; do
  if command -v "${rn%%:*}" >/dev/null 2>&1; then
    AVAILABLE="$AVAILABLE $rn"
  else
    case "$rn" in
      bash:-c|sh:-c) bad "required shell missing: ${rn%%:*}" ;;
      *) note "${rn%%:*} not installed: its ${rn#*:} rows are skipped, not passed" ;;
    esac
  fi
done

for rn in $AVAILABLE; do
  L="${rn%%:*} ${rn#*:}"

  shell_run "$rn" "$FX/scripts/jira" "$BLOCK_CMD" "$EV_PRE"
  if [ "$RC" -eq 0 ] && deny_reason_has 'probe-guard reached (primary)'; then ok "R1 [$L] block form from the repo's scripts/jira reaches the primary's guard"
  else bad "R1 [$L] block form from the repo's scripts/jira (rc=$RC out=$OUT err=$ERR)"; fi

  shell_run "$rn" "$WT/scripts/jira" "$BLOCK_CMD" "$EV_PRE"
  if [ "$RC" -eq 0 ] && deny_reason_has 'probe-guard reached (worktree)'; then ok "R2 [$L] block form from the worktree's scripts/jira reaches the worktree's guard"
  else bad "R2 [$L] block form from the worktree's scripts/jira (rc=$RC out=$OUT err=$ERR)"; fi

  shell_run "$rn" "$OUTSIDE" "$BLOCK_CMD" "$EV_PRE"
  if [ "$RC" -eq 0 ] && [ "$OUT" = "$BLOCK_JSON" ]; then ok "R3 [$L] block form outside any repo prints the fallback block JSON"
  else bad "R3 [$L] block form outside any repo (rc=$RC out=$OUT err=$ERR)"; fi

  shell_run "$rn" "$OUTSIDE" "$FAIL_CMD" "$EV_END"
  case "$ERR" in *"$FAIL_TEXT"*) r4_err=1 ;; *) r4_err=0 ;; esac
  if [ "$RC" -ne 0 ] && [ -z "$OUT" ] && [ "$r4_err" -eq 1 ]; then ok "R4 [$L] failure form outside any repo fails with the reason on stderr"
  else bad "R4 [$L] failure form outside any repo (rc=$RC out=$OUT err=$ERR)"; fi

  if [ "$real_git" -ne 1 ]; then
    bad "R6 [$L] precondition: $REPO_ROOT is not a git tree (a git archive export?)"
  else
    shell_run "$rn" "$REPO_ROOT/scripts/jira" "$READ_CMD" "$PAYLOAD_ENV"
    if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && deny_reason_has 'block-read-secrets'; then ok "R6 [$L] real Read|Grep command from scripts/jira denies a Read of .env"
    else bad "R6 [$L] real Read|Grep command from scripts/jira (rc=$RC out=$OUT err=$ERR)"; fi
  fi

  shell_run "$rn" "$FX/scripts/jira" "$FAIL_CMD" "$EV_END"
  case "$ERR" in *'probe-guard reached (primary)'*) r7_err=1 ;; *) r7_err=0 ;; esac
  if [ "$RC" -eq 0 ] && [ "$r7_err" -eq 1 ]; then ok "R7 [$L] failure form from the repo's scripts/jira reaches the guard (SessionEnd)"
  else bad "R7 [$L] failure form from the repo's scripts/jira (rc=$RC out=$OUT err=$ERR)"; fi

  shell_run "$rn" "$FX" "$BLOCK_CMD" "$EV_PRE"
  if [ "$RC" -eq 0 ] && deny_reason_has 'probe-guard reached (primary)'; then ok "C1 [$L] block form from the repo top reaches the primary's guard"
  else bad "C1 [$L] block form from the repo top (rc=$RC out=$OUT err=$ERR)"; fi

  shell_run "$rn" "$WT" "$BLOCK_CMD" "$EV_PRE"
  if [ "$RC" -eq 0 ] && deny_reason_has 'probe-guard reached (worktree)'; then ok "C2 [$L] block form from the worktree top reaches the worktree's guard"
  else bad "C2 [$L] block form from the worktree top (rc=$RC out=$OUT err=$ERR)"; fi

  if [ "$real_git" -ne 1 ]; then
    bad "C3 [$L] precondition: $REPO_ROOT is not a git tree (a git archive export?)"
  else
    shell_run "$rn" "$REPO_ROOT" "$READ_CMD" "$PAYLOAD_OK"
    if [ "$RC" -eq 0 ] && [ ! -s "$OUT_F" ]; then ok "C3 [$L] real Read|Grep command from the checkout top allows a harmless file"
    else bad "C3 [$L] real Read|Grep command from the checkout top (rc=$RC out=$OUT err=$ERR)"; fi
  fi
done

n=0; r5_bad=0
EVENT_CMDS="$(event_cmds)" || { bad "R5 could not read every command from .codex/hooks.json"; r5_bad=1; }
while IFS= read -r line; do
  [ -n "$line" ] || continue
  n=$((n+1))
  ev="${line%% *}"; cmd="${line#* }"
  chain="${cmd##* }"
  case "$cmd" in *" --lifecycle "*) kind=failure ;; *) kind=block ;; esac
  case "$ev" in SessionStart|Stop|SessionEnd) want=failure ;; *) want=block ;; esac
  if [ "$kind" != "$want" ]; then
    bad "R5 command $n on $ev takes the $kind form, its event wants the $want form"; r5_bad=1
  fi
  case "$cmd" in
    "sh -c '"*) ;;
    *) bad "R5 command $n starts with something other than 'sh -c' (a path relative to the session folder?): ${cmd%% *}"; r5_bad=1; continue ;;
  esac
  if [ -z "$chain" ] || [ "$(form "$kind" "$chain")" != "$cmd" ]; then
    bad "R5 command $n is not the $kind form of its own chain (chain: ${chain:-<none>})"; r5_bad=1
  fi
done <<EOF
$EVENT_CMDS
EOF
[ "$n" -gt 0 ] || { bad "R5 no command found in .codex/hooks.json"; r5_bad=1; }
[ "$r5_bad" -eq 0 ] && ok "R5 every one of the $n commands is its own form (block, or failure exactly when --lifecycle)"

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
