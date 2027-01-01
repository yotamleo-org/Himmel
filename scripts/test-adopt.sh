#!/usr/bin/env bash
# test-adopt.sh — smoke tests for scripts/adopt.sh (the one-click harness
# installer).
# shellcheck disable=SC2154,SC2034 # the fixture, sourced below, assigns and reads the shared state
set -euo pipefail

# shellcheck source=lib/adopt-test-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-test-fixture.sh"
unset HIMMEL_CONFIG_DIR


coloc="$work/coloc"; mkdir -p "$coloc"
printf '#!/usr/bin/env bash\nexit 0\n' > "$coloc/npm"; chmod +x "$coloc/npm"
printf '#!/usr/bin/env bash\nexit 0\n' > "$coloc/sed"; chmod +x "$coloc/sed"
synthetic_scrubbed=$(scrub_path "$coloc:$work/bin" qmd bun npm node uv pipx)
case ":$synthetic_scrubbed:" in
  *":$coloc:"*) fail "self-test: co-located dir with npm+sed was not scrubbed" ;;
esac
[ "$(PATH="$work/bin:$synthetic_scrubbed" command -v sed)" = "$work/bin/sed" ] \
  || fail "self-test: sed did not resolve via the hermetic stub dir after scrub"
echo "ok: self-test reproduces the co-located npm+sed dir case (scrubbed, sed still resolves via stub dir)"

set +e
out=$(bash "$adopt" --profile bogus --scope project 2>&1); rc=$?
set -e
[ "$rc" -eq 2 ] || fail "invalid --profile should exit 2 (got $rc)"
grepq "$out" "invalid --profile" || fail "missing invalid-profile diagnostic"
set +e
out=$(bash "$adopt" --profile core --scope bogus 2>&1); rc=$?
set -e
[ "$rc" -eq 2 ] || fail "invalid --scope should exit 2 (got $rc)"
echo "ok: invalid --profile / --scope rejected (exit 2)"

proj="$work/proj"; mkdir -p "$proj"
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$proj" >/dev/null
for f in scripts/hooks/block-edit-on-main.sh scripts/guardrails/lib.sh scripts/worktree.sh; do
  [ -f "$proj/$f" ] || fail "core/project did not copy $f"
done
[ -f "$proj/scripts/lib/project-mode.sh" ] || fail "core/project did not copy scripts/lib/project-mode.sh"
s="$proj/.claude/settings.json"
[ -f "$s" ] || fail "core/project did not write $s"
[ "$(jq '.hooks.PreToolUse | length' "$s")" = "4" ] || fail "expected 4 PreToolUse hooks"
jq -e '.hooks.PreToolUse[].hooks[].command | select(contains("$CLAUDE_PROJECT_DIR"))' "$s" >/dev/null \
  || fail "project-scope hooks must use \$CLAUDE_PROJECT_DIR"
echo "ok: core/project copies portable files + wires 4 \$CLAUDE_PROJECT_DIR hooks"

cp "$s" "$work/before.json"
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$proj" >/dev/null
diff -q "$work/before.json" "$s" >/dev/null || fail "core/project not idempotent"
echo "ok: core/project idempotent on re-run"

ss_cmd=$(jq -r '[.hooks.SessionStart[]?.hooks[]?.command | select(contains("inject-initiative"))] | .[0] // empty' "$proj/.claude/settings.local.json")
[ -n "$ss_cmd" ] || fail "core/project did not wire the inject-initiative SessionStart hook into the local file"
[ "$(jq '[.hooks.SessionStart[]?.hooks[]?.command | select(contains("inject-initiative"))] | length' "$s")" = "0" ] \
  || fail "core/project wired the clone-path inject-initiative hook into the shared file"
mkdir -p "$work/ss-clone"
printf 'HIMMEL_INITIATIVE=pr\n' > "$work/ss-clone/.env"
mkdir -p "$work/ss-station-conf" "$work/ss-no-conf"
printf 'HIMMEL_INITIATIVE=execute,prcheck,pr,ticket,merge,public,handover\n' > "$work/ss-station-conf/himmel.conf"
ss_ctl=$(cd "$proj" && unset HIMMEL_INITIATIVE HIMMEL_AFK HIMMEL_INITIATIVE_AFK && HIMMEL_CONFIG_DIR="$work/ss-station-conf" HIMMEL_REPO="$work/ss-clone" bash -c "$ss_cmd" </dev/null)
grepq "$ss_ctl" 'Active steps: execute,prcheck,pr,ticket,merge,public,handover' \
  || fail "the planted himmel.conf did not outrank the fixture .env, so the isolation below proves nothing (got: $ss_ctl)"
ss_out=$(cd "$proj" && unset HIMMEL_INITIATIVE HIMMEL_AFK HIMMEL_INITIATIVE_AFK && HIMMEL_CONFIG_DIR="$work/ss-no-conf" HIMMEL_REPO="$work/ss-clone" bash -c "$ss_cmd" </dev/null)
grepq "$ss_out" 'Active steps: pr' \
  || fail "the project-scope SessionStart hook did not name the active step (got: $ss_out)"
case "$ss_out" in
  *execute*) fail "the config layer's steps leaked into the fixture's step list (got: $ss_out)" ;;
esac
ss_idle=$(cd "$proj" && unset HIMMEL_INITIATIVE HIMMEL_AFK HIMMEL_INITIATIVE_AFK && HIMMEL_CONFIG_DIR="$work/ss-no-conf" HIMMEL_REPO="$work/no-such-clone" bash -c "$ss_cmd" </dev/null)
[ -z "$ss_idle" ] || fail "the project-scope SessionStart hook injected with no step set: $ss_idle"
[ "$(jq '[.hooks.SessionStart[]?.hooks[]?.command | select(contains("inject-initiative"))] | length' "$proj/.claude/settings.local.json")" = "1" ] \
  || fail "idempotent re-run left more than one inject-initiative hook"
echo "ok: core/project wires inject-initiative; a set step reaches the session, an unset one injects nothing"

if [ -e "$base_home/.claude/CLAUDE.md" ]; then
  fail "--scope project wrote $base_home/.claude/CLAUDE.md"
fi
if [ -e "$base_home/.codex/AGENTS.md" ]; then
  fail "--scope project wrote $base_home/.codex/AGENTS.md"
fi
echo "ok: core/project does not write ~/.claude/CLAUDE.md or ~/.codex/AGENTS.md"

printf 'chore: add himmel\n' > "$work/msg-noticket.txt"
gate_noticket() {
  (cd "$proj" && export HOME="$base_home" \
    && unset TICKET_ID_REQUIRED TICKET_ID_PATTERN TICKET_ID_EXEMPT_AUTHORS JIRA_PROJECT_KEY TRACKER \
    && bash scripts/hooks/check-commit-msg.sh "$work/msg-noticket.txt" >/dev/null 2>&1)
}
set +e
gate_noticket; rc_no_env=$?
printf 'TICKET_ID_REQUIRED=0\n' > "$proj/.env"
gate_noticket; rc_env=$?
rm -f "$proj/.env"
set -e
[ "$rc_no_env" -ne 0 ] || fail "control: a ticket-less message passed with no opt-out"
[ "$rc_env" -eq 0 ] || fail "TICKET_ID_REQUIRED=0 in the adopter project's .env did not reach the commit gate (rc=$rc_env)"
echo "ok: adopted commit gate reads TICKET_ID_REQUIRED=0 from the project .env"

tp="$work/trial-path"; mkdir -p "$tp"
git -C "$tp" init -q -b main
git -C "$tp" config user.email t@t; git -C "$tp" config user.name t
git -C "$tp" config commit.gpgsign false
git -C "$tp" commit -q --allow-empty -m "chore: initial commit"
out_tp=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tp" 2>&1)
[ "$(git -C "$tp" status --porcelain -- scripts | wc -l)" -gt 0 ] || fail "install without --commit-install must stay uncommitted"
[ ! -e "$tp/.gitignore" ] || fail "adopt wrote a .gitignore"
grep -qx '.claude/worktrees/' "$tp/.git/info/exclude" || fail "adopt did not add .claude/worktrees/ to info/exclude"
[ "$(grep -c -x '.env' "$tp/.git/info/exclude")" = "1" ] || fail "adopt did not add exactly one .env rule to info/exclude"
printed_tp=$(sed -n 's/^.*Commit it once with: //p' <<< "$out_tp")
[ -n "$printed_tp" ] || fail "install on main printed no 'Commit it once with:' line: $out_tp"
eval "printed_argv=($printed_tp)"
case "${printed_argv[1]:-}" in /*) ;; *) fail "the printed adopt.sh path must be absolute (got: $printed_tp)" ;; esac
head_before=$(git -C "$tp" rev-parse HEAD)
( cd "$tp" && HOME="$base_home" "${printed_argv[@]}" >/dev/null 2>&1 ) || fail "the printed line failed from the project cwd: $printed_tp"
[ "$(git -C "$tp" rev-parse HEAD)" != "$head_before" ] || fail "the printed line created no commit"
grep -q '^scripts/' <<< "$(git -C "$tp" show --name-only --format= HEAD)" || fail "the printed line's commit does not hold the installed scripts/"
[ "$(git -C "$tp" status --porcelain -- scripts .gitignore .claude/settings.json | wc -l)" -eq 0 ] || fail "the printed line left the install uncommitted"
echo "ok: the printed --commit-install line runs from the project cwd"
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tp" --commit-install >/dev/null
[ "$(git -C "$tp" status --porcelain -- scripts .gitignore .claude/settings.json | wc -l)" -eq 0 ] || fail "--commit-install left the install uncommitted"
[ "$(grep -c -x '.claude/worktrees/' "$tp/.git/info/exclude")" = "1" ] || fail "info/exclude rule duplicated on re-run"
printf 'HANDOVER_DIR=/x\n' > "$tp/.env"
status_env=$(git -C "$tp" status --porcelain)
grep -q '\.env' <<< "$status_env" && fail "a project .env shows in git status after adopt"
rm -f "$tp/.env"
[ "$(git -C "$tp" remote | wc -l)" -eq 0 ] || fail "fixture must have no remote"
(cd "$tp" && HOME="$base_home" bash scripts/worktree.sh feat/try-himmel >/dev/null 2>&1) || fail "worktree.sh failed in a project with no origin"
[ -f "$tp/.claude/worktrees/feat+try-himmel/scripts/worktree.sh" ] || fail "worktree cut after install lacks scripts/"
[ "$(git -C "$tp" status --porcelain | wc -l)" -eq 0 ] || fail "worktree dir shows up as untracked"
echo "ok: no-origin worktree, committable install, .claude/worktrees/ ignored"

te="$work/trial-edited"; mkdir -p "$te"
git -C "$te" init -q -b main
git -C "$te" config user.email t@t; git -C "$te" config user.name t
git -C "$te" config commit.gpgsign false
printf 'node_modules/\n' > "$te/.gitignore"
git -C "$te" add .gitignore
git -C "$te" commit -q -m "chore: initial commit"
printf 'my-private-notes/\n' >> "$te/.gitignore"
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$te" --commit-install >/dev/null
[ "$(git -C "$te" log --oneline | wc -l)" -eq 1 ] || fail "install commit swept in a user's uncommitted .gitignore edit"
echo "ok: pre-edited .gitignore blocks the auto-commit"

tq="$work/trial-pending"; mkdir -p "$tq"
git -C "$tq" init -q -b main
git -C "$tq" config user.email t@t; git -C "$tq" config user.name t
git -C "$tq" config commit.gpgsign false
git -C "$tq" commit -q --allow-empty -m "chore: initial commit"
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tq" >/dev/null
printf 'my-private-notes/\n' >> "$tq/.gitignore"
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tq" --commit-install >/dev/null
[ "$(git -C "$tq" log --oneline | wc -l)" -eq 1 ] || fail "install commit swept in an edit made after a declined install"
echo "ok: edit after a declined install blocks the auto-commit"

tr="$work/trial-staged"; mkdir -p "$tr"
git -C "$tr" init -q -b main
git -C "$tr" config user.email t@t; git -C "$tr" config user.name t
git -C "$tr" config commit.gpgsign false
printf 'node_modules/\n' > "$tr/.gitignore"
git -C "$tr" add .gitignore
git -C "$tr" commit -q -m "chore: initial commit"
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tr" >/dev/null
cp "$tr/.gitignore" "$work/trial-staged.gitignore"
printf 'my-private-notes/\n' >> "$tr/.gitignore"
git -C "$tr" add .gitignore
cp "$work/trial-staged.gitignore" "$tr/.gitignore"
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tr" --commit-install >/dev/null
[ "$(git -C "$tr" log --oneline | wc -l)" -eq 1 ] || fail "install commit swept in a staged .gitignore change"
echo "ok: staged edit after a declined install blocks the auto-commit"

un_home="$work/un-home"; ts="$un_home/trial-stopped"; mkdir -p "$ts" "$work/failbin"
git -C "$ts" init -q -b main
git -C "$ts" config user.email t@t; git -C "$ts" config user.name t
git -C "$ts" config commit.gpgsign false
git -C "$ts" commit -q --allow-empty -m "chore: initial commit"
cat > "$work/failbin/claude" <<STUB
#!/usr/bin/env bash
[ "\${1:-} \${2:-}" != "plugin list" ] || exit 1
exec bash "$work/bin/claude" "\$@"
STUB
chmod +x "$work/failbin/claude"
if PATH="$work/failbin:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$ts" >/dev/null 2>&1; then
  fail "fixture: a failing plugin step did not stop the install"
fi
grep -qx '.claude/settings.local.json' "$ts/.git/info/exclude" || fail "a stopped install left the local settings file unignored"
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$ts" --commit-install >/dev/null
[ "$(git -C "$ts" log --oneline | wc -l)" -eq 2 ] || fail "a repeat after a stopped install did not make the install commit"
echo "ok: a repeat after a stopped install commits the install"

printf 'my-own-notes/\n' >> "$ts/.git/info/exclude"
mkdir -p "$ts/sub"
printf 'KEY=fixture\n' > "$ts/.env"
printf 'KEY=fixture\n' > "$ts/sub/.env"
git -C "$ts" worktree add -q "$un_home/trial-linked" -b linked
printf 'KEY=fixture\n' > "$un_home/trial-linked/.env"
out_un=$(cd "$ts" && HOME="$un_home" TELEGRAM_CHANNEL_DIR="$un_home/.claude/channels/telegram" \
  BRIDGE_ROOT="$un_home/.claude/handover/bridge" HIMMELCTL_CACHE_DIR="$un_home/.claude/himmel" \
  HIMMEL_PROVENANCE_DIR="$un_home/.himmel" \
  bash "$repo_root/scripts/uninstall.sh" --yes --skip-tasks --skip-plugins </dev/null 2>&1) \
  || fail "uninstall of the stopped-install project failed: $out_un"
grep -qxF 'my-own-notes/' "$ts/.git/info/exclude" || fail "uninstall dropped the user's own exclude line"
grep -qF -e 'HIMMEL:exclude' -e '.claude/settings.local.json' "$ts/.git/info/exclude" \
  && fail "himmel's exclude lines survived uninstall"
grepq "$out_un" -F 'git no longer ignores: .claude/settings.local.json .env sub/.env ' || fail "uninstall did not warn that .env is no longer ignored: $out_un"
grepq "$out_un" -F 'trial-linked/.env -- do not commit' || fail "uninstall did not name the linked worktree's .env: $out_un"
echo "ok: uninstall removes himmel's exclude lines, keeps the user's and names what is no longer ignored"

for when in before between; do
  tu="$work/trial-stopped-$when"; mkdir -p "$tu/.claude"
  git -C "$tu" init -q -b main
  git -C "$tu" config user.email t@t; git -C "$tu" config user.name t
  git -C "$tu" config commit.gpgsign false
  git -C "$tu" commit -q --allow-empty -m "chore: initial commit"
  [ "$when" = between ] || printf '{}\n' > "$tu/.claude/settings.json"
  PATH="$work/failbin:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tu" >/dev/null 2>&1 \
    && fail "fixture: a failing plugin step did not stop the install ($when)"
  edited=.claude/settings.json
  if [ "$when" = between ]; then edited=.gitignore; printf 'my-private-notes/\n' >> "$tu/$edited"; fi
  out_tu=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tu" --commit-install 2>&1) \
    || fail "the repeat failed ($when): $out_tu"
  [ "$(git -C "$tu" log --oneline | wc -l)" -eq 1 ] || fail "install commit swept in a user's edit made $when the stopped install"
  grepq "$out_tu" -F "sweep them in): $edited" || fail "the held-back message does not name $edited ($when): $out_tu"
done
echo "ok: a user's edit before or between a stopped install and its repeat blocks the auto-commit and is named"

td="$work/trial-stopped-during"; mkdir -p "$td" "$work/editbin"
git -C "$td" init -q -b main
git -C "$td" config user.email t@t; git -C "$td" config user.name t
git -C "$td" config commit.gpgsign false
git -C "$td" commit -q --allow-empty -m "chore: initial commit"
cat > "$work/editbin/claude" <<STUB
#!/usr/bin/env bash
if [ "\${1:-} \${2:-}" = "plugin list" ]; then echo my-private-notes/ >> "$td/.gitignore"; exit 1; fi
exec bash "$work/bin/claude" "\$@"
STUB
chmod +x "$work/editbin/claude"
PATH="$work/editbin:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$td" >/dev/null 2>&1 \
  && fail "fixture: a failing plugin step did not stop the install (during)"
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$td" --commit-install >/dev/null
[ -z "$(git -C "$td" ls-files -- .gitignore)" ] || fail "install commit swept in a .gitignore edit made while the install ran"
echo "ok: a .gitignore edit made while a stopped install ran stays out of the install commit"

for mode in commit later stopped; do
  tw="$work/trial-while-$mode"; mkdir -p "$tw"
  git -C "$tw" init -q -b main
  git -C "$tw" config user.email t@t; git -C "$tw" config user.name t
  git -C "$tw" config commit.gpgsign false
  printf 'notes.txt\n' > "$tw/.worktreeinclude"
  git -C "$tw" add .worktreeinclude
  git -C "$tw" commit -q -m "chore: initial commit"
  cat > "$work/editbin/claude" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = plugin ] && [ ! -e "$work/edited-$mode" ]; then
  : > "$work/edited-$mode"
  echo '# my line' >> "$tw/scripts/worktree.sh"
  echo my-notes.txt >> "$tw/.worktreeinclude"
  jq '.env.MINE = "1"' "$tw/.claude/settings.json" > "$work/edited.json" && cp "$work/edited.json" "$tw/.claude/settings.json"
fi
[ "$mode:\${1:-} \${2:-}" != "stopped:plugin list" ] || exit 1
exec bash "$work/bin/claude" "\$@"
STUB
  flag=(); [ "$mode" != commit ] || flag=(--commit-install)
  rc_tw=0
  out_tw=$(PATH="$work/editbin:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tw" ${flag[@]+"${flag[@]}"} 2>&1) || rc_tw=$?
  [ -e "$work/edited-$mode" ] || fail "fixture: the edit during the install did not happen ($mode): $out_tw"
  if [ "$mode" = stopped ]; then
    [ "$rc_tw" -ne 0 ] || fail "fixture: a failing plugin step did not stop the install (while)"
  else
    [ "$rc_tw" -eq 0 ] || fail "the install failed after an edit during its run ($mode): $out_tw"
  fi
  if [ "$mode" = commit ]; then
    [ "$(git -C "$tw" log --oneline | wc -l)" -eq 2 ] || fail "an edit during the run stopped the whole install commit: $out_tw"
    committed=$(git -C "$tw" show --name-only --format= HEAD)
    grepq "$committed" -x scripts/guardrails/lib.sh || fail "the install commit lacks an untouched installed file"
    for f in scripts/worktree.sh .worktreeinclude .claude/settings.json; do
      if grepq "$committed" -xF "$f"; then fail "the install commit swept in $f, edited while the installer ran"; fi
      grepq "$out_tw" "left out of the install commit.* $f" || fail "the output does not name $f: $out_tw"
    done
  else
    out_tw=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tw" --commit-install 2>&1) || fail "the repeat failed ($mode): $out_tw"
    [ "$(git -C "$tw" log --oneline | wc -l)" -eq 1 ] || fail "the repeat committed an edit made while the first run was going ($mode)"
    grepq "$out_tw" -F "replaced scripts/worktree.sh (backed up to" || fail "the repeat replaced the edited scripts/worktree.sh without naming its backup ($mode): $out_tw"
    grepq "$out_tw" "sweep them in):.* .claude/settings.json" || fail "the repeat does not name .claude/settings.json ($mode): $out_tw"
  fi
  [ "$(jq -r .env.MINE "$tw/.claude/settings.json")" = 1 ] || fail "the user's settings edit is gone ($mode)"
  grep -qx my-notes.txt "$tw/.worktreeinclude" || fail "the user's .worktreeinclude edit is gone ($mode)"
done
echo "ok: a file edited while the installer ran stays out of its commit and is named"

real_git=$(command -v git); real_jq=$(command -v jq); real_mv=$(command -v mv)
new_trial() {
  mkdir -p "$1" "$work/late-$2"
  git -C "$1" init -q -b main
  git -C "$1" config user.email t@t; git -C "$1" config user.name t
  git -C "$1" config commit.gpgsign false
  git -C "$1" commit -q --allow-empty -m "chore: initial commit"
}
for mode in first unborn only busy moved overtaken; do
  tl="$work/trial-late-$mode"; new_trial "$tl" "git-$mode"
  if [ "$mode" = unborn ]; then git -C "$tl" update-ref -d HEAD; fi
  if [ "$mode" = only ]; then
    HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tl" --commit-install >/dev/null 2>&1 || fail "fixture: the first install failed"
    git -C "$tl" rm -q .worktreeinclude; git -C "$tl" commit -q --no-verify -m "chore: drop it"
  fi
  if [ "$mode" = first ]; then
    mkdir -p "$tl/.git/hooks"
    cat > "$tl/.git/hooks/prepare-commit-msg" <<'HOOK'
#!/bin/sh
echo >> "$1"
echo "Kept: yes" >> "$1"
echo hooked > hooked.txt
git add hooked.txt
HOOK
    printf '#!/bin/sh\necho ran >> "%s"\n' "$work/post-commit.log" > "$tl/.git/hooks/post-commit"
    chmod +x "$tl/.git/hooks/prepare-commit-msg" "$tl/.git/hooks/post-commit"
  fi
  before=$(git -C "$tl" rev-parse -q --verify HEAD || true)
  if [ "$mode" = moved ]; then
    echo extra > "$tl/extra.txt"; git -C "$tl" add extra.txt; git -C "$tl" commit -q -m "chore: extra"
  fi
  cat > "$work/late-git-$mode/git" <<STUB
#!/usr/bin/env bash
case " \$* " in *" update-ref "*"chore: add himmel"*)
  echo late-notes.txt >> "$tl/.worktreeinclude"
  if [ "$mode" = busy ]; then
    ( unset GIT_INDEX_FILE
      echo theirs > "$tl/theirs.txt"
      "$real_git" -C "$tl" add theirs.txt && echo added
      "$real_git" -C "$tl" commit -q --allow-empty -m "chore: theirs" && echo committed ) > "$work/busy.log" 2>&1
  fi
  if [ "$mode" = moved ]; then ( unset GIT_INDEX_FILE; "$real_git" -C "$tl" reset -q --soft "$before" ); fi
  if [ "$mode" = overtaken ]; then
    "$real_git" "\$@" || exit 1
    made=\$("$real_git" -C "$tl" rev-parse HEAD)
    exec "$real_git" -C "$tl" update-ref HEAD "\$("$real_git" -C "$tl" commit-tree -p "\$made" -m "chore: theirs" "\$made^{tree}")"
  fi ;;
esac
exec "$real_git" "\$@"
STUB
  chmod +x "$work/late-git-$mode/git"
  out_tl=$(PATH="$work/late-git-$mode:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tl" --commit-install 2>&1) || fail "the install failed (late, $mode): $out_tl"
  grep -qx late-notes.txt "$tl/.worktreeinclude" || fail "fixture: the edit right before the commit did not happen ($mode): $out_tl"
  [ ! -e "$tl/.git/index.lock" ] || fail "the installer left its lock on the index ($mode)"
  if [ "$mode" = moved ]; then
    [ "$(git -C "$tl" rev-parse HEAD)" = "$before" ] || fail "the install commit stays on a branch that moved meanwhile: $(git -C "$tl" log --oneline)"
    grepq "$(git -C "$tl" diff --cached --name-only)" -x extra.txt || fail "what the user's reset left staged is gone"
    grepq "$out_tl" "the branch moved while the install was being committed" || fail "the output does not say that the branch moved: $out_tl"
    continue
  fi
  if [ "$mode" = overtaken ]; then
    [ "$(git -C "$tl" log -2 --format=%s | tr '\n' '|')" = "chore: theirs|chore: add himmel|" ] || fail "a commit made right after the install commit is gone: $(git -C "$tl" log --oneline)"
    grepq "$out_tl" "the install commit holds the installer's version of: .worktreeinclude" || fail "the output does not name the file when another commit followed: $out_tl"
    continue
  fi
  if git -C "$tl" cat-file -e HEAD:.worktreeinclude 2>/dev/null; then fail "a file edited while git commit runs is in the install commit ($mode)"; fi
  git -C "$tl" cat-file -e HEAD:scripts/guardrails/lib.sh || fail "the install commit lacks an untouched installed file ($mode): $out_tl"
  case "$mode" in
    first)
      [ "$(git -C "$tl" rev-parse HEAD^)" = "$before" ] || fail "the install is not one commit on top of the user's"
      grepq "$(git -C "$tl" log -1 --format=%B)" -x "Kept: yes" || fail "the install commit lacks the line the project's hook added"
      [ -e "$tl/hooked.txt" ] || fail "fixture: the project's hook staged nothing"
      if git -C "$tl" cat-file -e HEAD:hooked.txt 2>/dev/null; then fail "the install commit holds a file the project's hook staged"; fi
      [ "$(cat "$work/post-commit.log")" = ran ] || fail "the project's post-commit hook did not run once" ;;
    busy)
      [ "$(git -C "$tl" rev-parse HEAD^)" = "$before" ] || fail "the install is not one commit on top of the user's (busy)"
      grep -q index.lock "$work/busy.log" || fail "fixture: the other Git program did not meet the lock: $(cat "$work/busy.log")"
      if grep -qE '^(added|committed)$' "$work/busy.log"; then fail "another Git program staged or committed while the install was committed"; fi
      git -C "$tl" add theirs.txt || fail "the user cannot stage after the install"
      [ "$(git -C "$tl" diff --cached --name-only)" = theirs.txt ] || fail "more than the user's own file is staged after the install"
      git -C "$tl" reset -q -- theirs.txt ;;
    unborn) [ "$(git -C "$tl" rev-list --count HEAD)" -eq 1 ] || fail "the install is not the one first commit" ;;
    only) [ "$(git -C "$tl" rev-parse HEAD)" = "$before" ] || fail "an install with nothing left to commit leaves a commit" ;;
  esac
  [ "$(git -C "$tl" status --porcelain -- .worktreeinclude)" = "?? .worktreeinclude" ] || fail "the late edit is not left as the user's own file ($mode)"
  [ -z "$(git -C "$tl" diff --cached --name-only)" ] || fail "the install left something staged ($mode)"
  grepq "$out_tl" "left out of the install commit.* .worktreeinclude" || fail "the output does not name the late edit ($mode): $out_tl"
done
echo "ok: an edit made while git commit runs stays out of the install commit and is named"

tb="$work/trial-before"; new_trial "$tb" before
cat > "$work/late-before/git" <<STUB
#!/usr/bin/env bash
case "\${GIT_INDEX_FILE:-}:\$*" in
  *adopt-index.*"hash-object --path"*) [ -e "$work/edited-before" ] || { : > "$work/edited-before"; echo before-notes.txt >> "$tb/.worktreeinclude"; } ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-before/git"
out_tb=$(PATH="$work/late-before:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tb" --commit-install 2>&1) || fail "the install failed (before): $out_tb"
grep -qx before-notes.txt "$tb/.worktreeinclude" || fail "fixture: the edit after staging did not happen: $out_tb"
git -C "$tb" cat-file -e HEAD:scripts/guardrails/lib.sh || fail "the install commit lacks an untouched installed file (before): $out_tb"
if git -C "$tb" cat-file -e HEAD:.worktreeinclude 2>/dev/null; then fail "a file edited between staging and git commit is in the install commit"; fi
grepq "$out_tb" "left out of the install commit.* .worktreeinclude" || fail "the output does not name the file edited after staging: $out_tb"
echo "ok: a file edited between staging and git commit is not in the install commit and is named"

tm="$work/trial-merge"; new_trial "$tm" merge
git -C "$tm" checkout -q -b side; echo side > "$tm/story.txt"; git -C "$tm" add story.txt; git -C "$tm" commit -q -m "chore: side"
git -C "$tm" checkout -q main; echo main > "$tm/story.txt"; git -C "$tm" add story.txt; git -C "$tm" commit -q -m "chore: main"
if git -C "$tm" merge -q side >/dev/null 2>&1; then fail "fixture: the merge has no conflict"; fi
merge_head=$(git -C "$tm" rev-parse MERGE_HEAD); merge_base=$(git -C "$tm" rev-parse HEAD)
out_tm=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tm" --commit-install 2>&1) || true
[ "$(git -C "$tm" rev-parse HEAD)" = "$merge_base" ] || fail "the install committed in the middle of the user's merge: $out_tm"
[ "$(git -C "$tm" rev-parse -q --verify MERGE_HEAD)" = "$merge_head" ] || fail "the install ended the user's merge: $out_tm"
grepq "$out_tm" "finish it first" || fail "the output does not say that a merge is going on: $out_tm"
echo "ok: an install in the middle of a merge commits nothing and leaves the merge as it was"

tx="$work/trial-deleted"; new_trial "$tx" deleted
printf 'notes.txt\n' > "$tx/.worktreeinclude"; git -C "$tx" add .worktreeinclude; git -C "$tx" commit -q -m "chore: notes"
git -C "$tx" config core.autocrlf true
cat > "$work/late-deleted/git" <<STUB
#!/usr/bin/env bash
case "\${GIT_INDEX_FILE:-}:\$*" in
  *adopt-index.*read-tree*) : > "$work/edited-deleted"; rm -f "$tx/.worktreeinclude" ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-deleted/git"
out_tx=$(PATH="$work/late-deleted:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tx" --commit-install 2>&1) || fail "the install failed (deleted): $out_tx"
[ -e "$work/edited-deleted" ] || fail "fixture: the deletion during the commit did not happen: $out_tx"
git -C "$tx" cat-file -e HEAD:.worktreeinclude 2>/dev/null || fail "the install commit deleted a file the user removed while the installer ran: $out_tx"
git -C "$tx" cat-file -e HEAD:scripts/guardrails/lib.sh 2>/dev/null || fail "with core.autocrlf an untouched installed file is left out of the install commit: $out_tx"
[ "$(grep -F 'left out of the install commit' <<< "$out_tx" | sed 's/.*ran: //')" = .worktreeinclude ] || fail "the output does not name just the deleted file: $out_tx"
echo "ok: a file deleted while the installer runs is named and stays in git, and core.autocrlf leaves nothing else out"

tg="$work/trial-gone"; new_trial "$tg" gone
cat > "$work/late-gone/git" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"symbolic-ref --short -q HEAD"*)
    if [ ! -e "$work/edited-gone" ] && [ -e "$tg/scripts/worktree.sh" ] && grep -qxF .claude/settings.local.json "$tg/.worktreeinclude" 2>/dev/null; then
      : > "$work/edited-gone"; rm -f "$tg/scripts/worktree.sh" "$tg/.worktreeinclude"
    fi ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-gone/git"
out_tg=$(PATH="$work/late-gone:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tg" --commit-install 2>&1) || fail "the install failed (gone): $out_tg"
[ -e "$work/edited-gone" ] || fail "fixture: the deletion right before the commit did not happen: $out_tg"
git -C "$tg" cat-file -e HEAD:scripts/guardrails/lib.sh || fail "the install commit lacks an untouched installed file (gone): $out_tg"
for gone in scripts/worktree.sh .worktreeinclude; do
  if git -C "$tg" cat-file -e "HEAD:$gone" 2>/dev/null; then fail "a file deleted before the commit is in it ($gone)"; fi
  grepq "$out_tg" "left out of the install commit.* $gone" || fail "the output does not name the deleted $gone: $out_tg"
done
echo "ok: files deleted after they were installed and before the commit are named"

tq="$work/trial-staged-own"; new_trial "$tq" staged-own
cat > "$work/late-staged-own/git" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"symbolic-ref --short -q HEAD"*)
    if [ ! -e "$work/edited-staged-own" ] && grep -qxF .claude/settings.local.json "$tq/.worktreeinclude" 2>/dev/null; then
      : > "$work/edited-staged-own"
      cp "$tq/.worktreeinclude" "$work/before-staged"; echo staged-notes.txt >> "$tq/.worktreeinclude"
      "$real_git" -C "$tq" add .worktreeinclude; cp "$work/before-staged" "$tq/.worktreeinclude"
    fi ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-staged-own/git"
out_tq=$(PATH="$work/late-staged-own:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tq" --commit-install 2>&1) || fail "the install failed (staged): $out_tq"
[ -e "$work/edited-staged-own" ] || fail "fixture: the edit was not staged: $out_tq"
git -C "$tq" cat-file -e HEAD:scripts/guardrails/lib.sh || fail "the install commit lacks an untouched installed file (staged): $out_tq"
if grepq "$(git -C "$tq" show HEAD:.worktreeinclude 2>/dev/null)" staged-notes; then fail "the install commit swept in what the user staged"; fi
grepq "$(git -C "$tq" show :.worktreeinclude)" -x staged-notes.txt || fail "what the user staged while the installer ran is no longer staged"
echo "ok: what the user stages while the installer runs stays staged and out of the install commit"

ty="$work/trial-locked"; new_trial "$ty" locked
before=$(git -C "$ty" rev-parse HEAD); : > "$ty/.git/index.lock"
out_ty=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$ty" --commit-install 2>&1) || fail "the install failed (locked): $out_ty"
[ "$(git -C "$ty" rev-parse HEAD)" = "$before" ] || fail "the install committed while another Git program held the index"
[ -e "$ty/.git/index.lock" ] || fail "the installer removed another Git program's lock"
grepq "$out_ty" "another Git program is working in" || fail "the output does not say why the install is not committed: $out_ty"
rm -f "$ty/.git/index.lock"
out_ty=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$ty" --commit-install 2>&1) || fail "the repeat failed (locked): $out_ty"
git -C "$ty" cat-file -e HEAD:.claude/settings.json 2>/dev/null || fail "the repeat after the other Git program ended does not commit the install: $out_ty"
tm2="$work/trial-gate"; new_trial "$tm2" gate
cat > "$work/late-gate/jq" <<STUB
#!/usr/bin/env bash
"$real_jq" "\$@"; rc=\$?
case "\$*" in
  *"--argjson specs"*block-unresolved-cr-merge*)
    if [ ! -e "$work/edited-gate" ]; then
      : > "$work/edited-gate"
      "$real_jq" '.env.MINE = "1"' "$tm2/.claude/settings.json" > "$work/gate.json" && cp "$work/gate.json" "$tm2/.claude/settings.json"
    fi ;;
esac
exit "\$rc"
STUB
chmod +x "$work/late-gate/jq"
rc_tm2=0
out_tm2=$(PATH="$work/late-gate:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tm2" --commit-install 2>&1) || rc_tm2=$?
[ -e "$work/edited-gate" ] || fail "fixture: the edit before the merge gate is wired did not happen: $out_tm2"
[ "$(jq -r .env.MINE "$tm2/.claude/settings.json")" = 1 ] || fail "the user's edit to the settings is gone (gate): $out_tm2"
[ "$rc_tm2" -ne 0 ] || fail "an install that could not wire the merge gate says it is done: $out_tm2"
grepq "$out_tm2" "your version stays; run the install again" || fail "the output does not say what to do (gate): $out_tm2"
echo "ok: settings saved while the installer is about to rewrite them stay, and the installer says so"

te="$work/trial-empty-message"; new_trial "$te" empty-message
mkdir -p "$te/.git/hooks"; cat > "$te/.git/hooks/prepare-commit-msg" <<'HOOK'
#!/bin/sh
: > "$1"
HOOK
chmod +x "$te/.git/hooks/prepare-commit-msg"
before=$(git -C "$te" rev-parse HEAD)
out_te=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$te" --commit-install 2>&1) || fail "the install failed (empty message): $out_te"
[ "$(git -C "$te" rev-parse HEAD)" = "$before" ] || fail "the install made a commit with an empty message"
grepq "$out_te" "left the commit message empty" || fail "the output does not say why the install is not committed (empty message): $out_te"
for when in first second; do
  tq="$work/trial-refused-$when"; new_trial "$tq" "refused-$when"; mkdir -p "$tq/.git/hooks"
  [ "$when" = second ] || : > "$work/refuse-first"
  cat > "$tq/.git/hooks/reference-transaction" <<HOOK
#!/bin/sh
case "\$1" in
  prepared) [ ! -e "$work/refuse-$when" ] || exit 1 ;;
  committed) [ -e "$work/refuse-$when" ] || { : > "$work/refuse-$when"; echo my-late-notes.txt >> "$tq/.worktreeinclude"; } ;;
esac
HOOK
  chmod +x "$tq/.git/hooks/reference-transaction"
  out_tq=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tq" --commit-install 2>&1) || fail "the install failed (refused $when): $out_tq"
  grepq "$out_tq" "Git refused to" || fail "the output does not say that Git refused the commit ($when): $out_tq"
  if grepq "$out_tq" "branch moved\|another commit followed"; then fail "the output blames another commit for a refusal ($when): $out_tq"; fi
done
[ "$(git -C "$work/trial-refused-first" log --oneline | wc -l)" -eq 1 ] || fail "a refused install commit is on the branch"
grepq "$(git -C "$work/trial-refused-second" log --oneline)" "add himmel" || fail "fixture: the first update was refused too"
grep -qx my-late-notes.txt "$work/trial-refused-second/.worktreeinclude" || fail "the user's edit is gone after a refused update"
echo "ok: when Git itself refuses the install commit, the installer says so and blames nobody else"
tf="$work/trial-wire-fails"; new_trial "$tf" wire-fails; mkdir -p "$tf/.claude"
echo '{"env":{"OLD":"1"}}' > "$tf/.claude/settings.json"; git -C "$tf" add .claude; git -C "$tf" commit -q -m "chore: settings"
cat > "$work/late-wire-fails/cat" <<STUB
#!/usr/bin/env bash
if [ "\$*" = "$tf/.claude/settings.json" ] && [ ! -e "$work/edited-wire-fails" ]; then
  : > "$work/edited-wire-fails"
  echo '{"env":{"OLD":"1","MINE":"1"}}' > "$tf/.claude/settings.json"
  echo broken; exit 0
fi
exec "$(command -v cat)" "\$@"
STUB
chmod +x "$work/late-wire-fails/cat"
if out_tf=$(PATH="$work/late-wire-fails:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tf" --commit-install 2>&1); then fail "fixture: the failing hook wiring did not stop the install: $out_tf"; fi
[ -e "$work/edited-wire-fails" ] || fail "fixture: the edit before the failing hook wiring did not happen: $out_tf"
out_tf=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tf" --commit-install 2>&1) || fail "the repeat failed (wire-fails): $out_tf"
if grepq "$(git -C "$tf" show HEAD:.claude/settings.json)" MINE; then fail "the repeat committed an edit made before the hook wiring failed: $out_tf"; fi
grepq "$out_tf" "sweep them in): .*.claude/settings.json" || fail "the repeat does not name the settings (wire-fails): $out_tf"
echo "ok: settings saved right before the hook wiring fails are named by the repeat and stay out of the install commit"
tg="$work/trial-fails-written"; new_trial "$tg" fails-written; mkdir -p "$tg/.claude"
echo '{"env":{"OLD":"1"}}' > "$tg/.claude/settings.json"; git -C "$tg" add .claude; git -C "$tg" commit -q -m "chore: settings"
cat > "$work/late-fails-written/mv" <<STUB
#!/usr/bin/env bash
"$(command -v mv)" "\$@" || exit 1
if [ "\${!#}" = "$tg/.claude/settings.json" ]; then : > "$work/moved-fails-written"; exit 1; fi
STUB
cat > "$work/late-fails-written/git" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"hash-object -- .claude/settings.json")
    if [ -e "$work/moved-fails-written" ] && [ ! -e "$work/edited-fails-written" ]; then
      "$real_git" "\$@"; : > "$work/edited-fails-written"
      echo '{"env":{"OLD":"1","MINE":"1"}}' > "$tg/.claude/settings.json"; exit 0
    fi ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-fails-written/mv" "$work/late-fails-written/git"
if out_tg=$(PATH="$work/late-fails-written:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tg" --commit-install 2>&1); then fail "fixture: the hook wiring that fails after its write did not stop the install: $out_tg"; fi
[ -e "$work/edited-fails-written" ] || fail "fixture: the edit after the written settings were checked did not happen: $out_tg"
out_tg=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tg" --commit-install 2>&1) || fail "the repeat failed (fails-written): $out_tg"
if grepq "$(git -C "$tg" show HEAD:.claude/settings.json)" MINE; then fail "the repeat committed an edit made right after the written settings were checked: $out_tg"; fi
grepq "$out_tg" "sweep them in): .*.claude/settings.json" || fail "the repeat does not name the settings (fails-written): $out_tg"
echo "ok: settings saved right after a failed hook wiring is checked are named by the repeat and stay out of the install commit"
tn2="$work/trial-late-note"; new_trial "$tn2" late-note; mkdir -p "$tn2/.git/hooks"
echo node_modules/ > "$tn2/.gitignore"; git -C "$tn2" add .gitignore; git -C "$tn2" commit -q -m "chore: ignore"
cat > "$tn2/.git/hooks/reference-transaction" <<'HOOK'
#!/bin/sh
[ "$1" != prepared ] || exit 1
HOOK
chmod +x "$tn2/.git/hooks/reference-transaction"
cat > "$work/late-late-note/git" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"hash-object -- .gitignore") [ -e "$work/edited-late-note" ] || { : > "$work/edited-late-note"; echo my-late-notes.txt >> "$tn2/.worktreeinclude"; } ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-late-note/git"
out_tn2=$(PATH="$work/late-late-note:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tn2" --commit-install 2>&1) || fail "the install failed (late note): $out_tn2"
[ -e "$work/edited-late-note" ] || fail "fixture: the edit while the installer writes its note did not happen: $out_tn2"
rm -f "$tn2/.git/hooks/reference-transaction"
out_tn2=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tn2" --commit-install 2>&1) || fail "the repeat failed (late note): $out_tn2"
if grepq "$(git -C "$tn2" log --oneline)" "add himmel"; then fail "the repeat committed although a file was edited while the installer wrote its note: $out_tn2"; fi
grepq "$out_tn2" "sweep them in): .*.worktreeinclude" || fail "the repeat does not name .worktreeinclude (late note): $out_tn2"
echo "ok: a file saved while the installer writes its note is named by the repeat and stays out of the install commit"
for note in new old; do
  tm3="$work/trial-mode-$note"; new_trial "$tm3" mode-$note
  HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tm3" >/dev/null 2>&1 || fail "fixture: the first install failed (mode, $note note)"
  if [ "$note" = old ]; then
    sed 's/ .*//' "$tm3/.git/himmel-install-pending" > "$work/old-note"; cp "$work/old-note" "$tm3/.git/himmel-install-pending"
  fi
  chmod +x "$tm3/.worktreeinclude"
  out_tm3=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tm3" --commit-install 2>&1) || fail "the repeat failed (mode, $note note): $out_tm3"
  if grepq "$(git -C "$tm3" log --oneline)" "add himmel"; then fail "the repeat committed a mode changed between two runs: $out_tm3"; fi
  grepq "$out_tm3" "sweep them in): .worktreeinclude *$" || fail "the repeat does not name just .worktreeinclude (mode, $note note): $out_tm3"
  chmod -x "$tm3/.worktreeinclude"
  out_tm3=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tm3" --commit-install 2>&1) || fail "the third run failed (mode, $note note): $out_tm3"
  grepq "$(git -C "$tm3" log --oneline)" "add himmel" || fail "the install is not committed once the mode is back: $out_tm3"
done
echo "ok: a file made executable between two runs is named and stays out of the install commit, also with the note of an older version"
tc="$work/trial-copy-fails"; new_trial "$tc" copy-fails
cat > "$work/late-copy-fails/cat" <<STUB
#!/usr/bin/env bash
case "\$*" in
  "$tc/"*|"$base_home/"*) ;;
  /*/settings.json) : > "$work/refused-copy-fails"; exit 1 ;;
esac
exec "$(command -v cat)" "\$@"
STUB
chmod +x "$work/late-copy-fails/cat"
out_tc=$(PATH="$work/late-copy-fails:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tc" --commit-install 2>&1) || fail "a failed trial on a copy stopped the install: $out_tc"
[ -e "$work/refused-copy-fails" ] || fail "fixture: no copy of the settings was read: $out_tc"
grepq "$out_tc" "could not be tried on a copy first" || fail "the installer does not say that the trial on a copy failed: $out_tc"
grepq "$out_tc" "left out of the install commit.* .claude/settings.json" || fail "the output does not name the settings (copy-fails): $out_tc"
echo "ok: when the settings change cannot be tried on a copy, the installer says so, goes on and leaves the file out of the commit"
te2="$work/trial-no-marker"; new_trial "$te2" no-marker
mkdir -p "$te2/.git/hooks"; printf '#!/bin/sh\nmkdir -p "%s"\nexit 1\n' "$te2/.git/himmel-install-pending" > "$te2/.git/hooks/prepare-commit-msg"; chmod +x "$te2/.git/hooks/prepare-commit-msg"
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$te2" --commit-install >/dev/null 2>&1 || true
[ -d "$te2/.git/himmel-install-pending" ] || fail "fixture: the hook did not run"
[ ! -e "$te2/.git/index.lock" ] || fail "the installer left its lock on the index when it could not write its note"
echo "ok: an empty commit message commits nothing, and the lock is released also when the installer cannot write its note"
echo "ok: with another Git program at work the install is not committed, that program keeps its lock, and a repeat commits the install"

tv="$work/trial-modes"; new_trial "$tv" modes
cat > "$work/late-modes/git" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"symbolic-ref --short -q HEAD"*)
    if [ ! -e "$work/edited-modes" ] && grep -qxF .claude/settings.local.json "$tv/.worktreeinclude" 2>/dev/null; then
      : > "$work/edited-modes"; chmod -x "$tv/scripts/worktree.sh"; chmod +x "$tv/.worktreeinclude"
    fi ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-modes/git"
out_tv=$(PATH="$work/late-modes:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tv" --commit-install 2>&1) || fail "the install failed (modes): $out_tv"
[ -e "$work/edited-modes" ] || fail "fixture: the modes were not changed: $out_tv"
for f in scripts/worktree.sh .worktreeinclude; do
  if git -C "$tv" cat-file -e "HEAD:$f" 2>/dev/null; then fail "a file whose mode the user changed is in the install commit ($f)"; fi
done
[ "$(grep -F 'left out of the install commit' <<< "$out_tv" | sed 's/.*ran: //' | tr ' ' '\n' | LC_ALL=C sort | tr '\n' ' ')" = ".worktreeinclude scripts/worktree.sh " ] || fail "the output does not name just the two files with a changed mode: $out_tv"
tv2="$work/trial-mode-early"; new_trial "$tv2" mode-early
cat > "$work/late-mode-early/jq" <<STUB
#!/usr/bin/env bash
if [ ! -e "$work/edited-mode-early" ] && [ -x "$tv2/scripts/worktree.sh" ]; then : > "$work/edited-mode-early"; chmod -x "$tv2/scripts/worktree.sh"; fi
exec "$real_jq" "\$@"
STUB
chmod +x "$work/late-mode-early/jq"
out_tv2=$(PATH="$work/late-mode-early:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tv2" --commit-install 2>&1) || fail "the install failed (early mode): $out_tv2"
[ -e "$work/edited-mode-early" ] || fail "fixture: the mode was not changed right after the copy: $out_tv2"
if git -C "$tv2" cat-file -e HEAD:scripts/worktree.sh 2>/dev/null; then fail "a file whose mode the user changed right after the copy is in the install commit"; fi
grepq "$out_tv2" "left out of the install commit.* scripts/worktree.sh" || fail "the output does not name the file whose mode changed right after the copy: $out_tv2"
echo "ok: a file whose executable bit the user changes stays out of the install commit and is named"

tw2="$work/trial-staged-mode"; new_trial "$tw2" staged-mode
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tw2" --commit-install >/dev/null 2>&1 || fail "fixture: the first install failed (staged mode)"
git -C "$tw2" rm -q --cached scripts/guardrails/lib.sh
git -C "$tw2" update-ref HEAD "$(git -C "$tw2" commit-tree -p HEAD -m "chore: without it" "$(git -C "$tw2" write-tree)")"
cat > "$work/late-staged-mode/git" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"symbolic-ref --short -q HEAD"*) "$real_git" -C "$tw2" update-index --chmod=-x scripts/worktree.sh ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-staged-mode/git"
out_tw2=$(PATH="$work/late-staged-mode:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tw2" --commit-install 2>&1) || fail "the install failed (staged mode): $out_tw2"
git -C "$tw2" cat-file -e HEAD:scripts/guardrails/lib.sh || fail "the repeat does not commit the missing file: $out_tw2"
case "$(git -C "$tw2" ls-files -s -- scripts/worktree.sh)" in "100644 "*) ;; *) fail "the mode the user staged is no longer staged" ;; esac
case "$(git -C "$tw2" ls-tree HEAD -- scripts/worktree.sh)" in "100755 "*) ;; *) fail "the install commit holds the mode the user staged" ;; esac
echo "ok: a mode the user stages while the installer runs stays staged and out of the install commit"

tr="$work/trial-reverted"; new_trial "$tr" reverted
cat > "$work/late-reverted/git" <<STUB
#!/usr/bin/env bash
case "\${GIT_INDEX_FILE:-}:\$*" in
  *adopt-index.*" add "*)
    : > "$work/edited-reverted"
    cp "$tr/.worktreeinclude" "$work/before-revert"; echo reverted-notes.txt >> "$tr/.worktreeinclude"
    "$real_git" "\$@"; rc=\$?
    cp "$work/before-revert" "$tr/.worktreeinclude"; exit "\$rc" ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-reverted/git"
out_tr=$(PATH="$work/late-reverted:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tr" --commit-install 2>&1) || fail "the install failed (reverted): $out_tr"
[ -e "$work/edited-reverted" ] || fail "fixture: the edit while the installer staged its files did not happen: $out_tr"
git -C "$tr" cat-file -e HEAD:scripts/guardrails/lib.sh || fail "the install commit lacks an untouched installed file (reverted): $out_tr"
if grepq "$(git -C "$tr" show HEAD:.worktreeinclude 2>/dev/null)" reverted-notes; then fail "the install commit swept in an edit that was staged and then taken back"; fi
echo "ok: an edit that was staged and then taken back stays out of the install commit"

ts="$work/trial-hooks"; new_trial "$ts" hooks
cat > "$work/late-hooks/jq" <<STUB
#!/usr/bin/env bash
if [ ! -e "$work/edited-hooks" ] && grep -q '"PreToolUse"' "$ts/.claude/settings.json" 2>/dev/null; then
  : > "$work/edited-hooks"
  "$real_jq" '.env.MINE = "1"' "$ts/.claude/settings.json" > "$work/hooks.json" && cp "$work/hooks.json" "$ts/.claude/settings.json"
fi
exec "$real_jq" "\$@"
STUB
chmod +x "$work/late-hooks/jq"
tk="$work/trial-plugin-key"; new_trial "$tk" key
cat > "$work/late-key/claude" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = plugin ] && [ ! -e "$work/edited-key" ]; then
  : > "$work/edited-key"
  "$real_jq" '.enabledPlugins["mine@elsewhere"] = true' "$tk/.claude/settings.json" > "$work/key.json" && cp "$work/key.json" "$tk/.claude/settings.json"
fi
exec bash "$work/bin/claude" "\$@"
STUB
chmod +x "$work/late-key/claude"
tu="$work/trial-url"; new_trial "$tu" url
cat > "$work/late-url/claude" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = plugin ] && [ ! -e "$work/edited-url" ]; then
  : > "$work/edited-url"
  "$real_jq" '.extraKnownMarketplaces["openai-codex"] = {source: {source: "url", url: "https://example.invalid/mine.git"}, autoUpdate: true}' "$tu/.claude/settings.json" > "$work/url.json" && cp "$work/url.json" "$tu/.claude/settings.json"
fi
exec bash "$work/bin/claude" "\$@"
STUB
chmod +x "$work/late-url/claude"
tz="$work/trial-off"; new_trial "$tz" off
cat > "$work/late-off/claude" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = plugin ] && [ ! -e "$work/edited-off" ]; then
  : > "$work/edited-off"
  "$real_jq" '.enabledPlugins["codex@openai-codex"] = false' "$tz/.claude/settings.json" > "$work/off.json" && cp "$work/off.json" "$tz/.claude/settings.json"
fi
exec bash "$work/bin/claude" "\$@"
STUB
chmod +x "$work/late-off/claude"
to="$work/trial-own-key"; new_trial "$to" own
cat > "$work/late-own/jq" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *onDemandPlugins*to_entries*)
    if [ ! -e "$work/edited-own" ] && "$real_jq" -e '.enabledPlugins["himmel-ops@himmel"] == true' "$to/.claude/settings.json" >/dev/null 2>&1; then
      : > "$work/edited-own"
      "$real_jq" '.enabledPlugins["himmel-ops@himmel"] = false' "$to/.claude/settings.json" > "$work/own.json" && cp "$work/own.json" "$to/.claude/settings.json"
    fi ;;
esac
exec "$real_jq" "\$@"
STUB
chmod +x "$work/late-own/jq"
tp2="$work/trial-strip"; new_trial "$tp2" strip
cat > "$work/late-strip/jq" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"end-session-wiki[.]sh"*)
    if [ ! -e "$work/edited-strip" ] && [ -s "$tp2/.claude/settings.json" ]; then
      : > "$work/edited-strip"
      "$real_jq" '.env.MINE = "1"' "$tp2/.claude/settings.json" > "$work/strip.json" && cp "$work/strip.json" "$tp2/.claude/settings.json"
    fi ;;
esac
exec "$real_jq" "\$@"
STUB
chmod +x "$work/late-strip/jq"
tp3="$work/trial-replaced"; new_trial "$tp3" replaced
tp4="$work/trial-wired"; new_trial "$tp4" wired
for late in "replaced:$tp3:.unwiresl." "wired:$tp4:.settings-write."; do
  dir=${late#*:}; temp=${dir#*:}; dir=${dir%%:*}; late=${late%%:*}
  cat > "$work/late-$late/mv" <<STUB
#!/usr/bin/env bash
"$real_mv" "\$@" || exit 1
case "\$*" in *"$temp"*) : > "$work/seen-$late" ;; esac
case "\$*" in
  *" $dir/.claude/settings.json")
    if [ -e "$work/seen-$late" ] && [ ! -e "$work/edited-$late" ]; then
      : > "$work/edited-$late"
      "$real_jq" '.env.MINE = "1"' "$dir/.claude/settings.json" > "$work/$late.json" && cp "$work/$late.json" "$dir/.claude/settings.json"
    fi ;;
esac
STUB
  chmod +x "$work/late-$late/mv"
done
tp5="$work/trial-read"; new_trial "$tp5" read
tp6="$work/trial-stripped"; new_trial "$tp6" stripped
for late in "read:$tp5:arg re " "stripped:$tp6:slurpfile loc "; do
  dir=${late#*:}; asked=${dir#*:}; dir=${dir%%:*}; late=${late%%:*}
  cat > "$work/late-$late/jq" <<STUB
#!/usr/bin/env bash
"$real_jq" "\$@"; rc=\$?
case "\$*" in
  *"--$asked"*)
    if [ ! -e "$work/edited-$late" ] && [ -s "$dir/.claude/settings.json" ]; then
      : > "$work/edited-$late"
      "$real_jq" '.env.MINE = "1"' "$dir/.claude/settings.json" > "$work/$late.json" && cp "$work/$late.json" "$dir/.claude/settings.json"
    fi ;;
esac
exit "\$rc"
STUB
  chmod +x "$work/late-$late/jq"
done
for late in read:"$tp5" stripped:"$tp6" replaced:"$tp3" wired:"$tp4" hooks:"$ts" key:"$tk" url:"$tu" off:"$tz" own:"$to" strip:"$tp2"; do
  dir=${late#*:}; late=${late%%:*}
  out_ts=$(PATH="$work/late-$late:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$dir" --commit-install 2>&1) || fail "the install failed ($late): $out_ts"
  [ -e "$work/edited-$late" ] || fail "fixture: the edit to the settings did not happen ($late): $out_ts"
  if git -C "$dir" cat-file -e HEAD:.claude/settings.json 2>/dev/null; then fail "the install commit swept in an edit to the settings ($late)"; fi
  grepq "$out_ts" "left out of the install commit.* .claude/settings.json" || fail "the output does not name the settings ($late): $out_ts"
  case "$late" in read|stripped|replaced|wired|hooks|strip) [ "$(jq -r .env.MINE "$dir/.claude/settings.json")" = 1 ] || fail "the user's edit to the settings is gone ($late): $out_ts" ;; esac
done
jq -e '.enabledPlugins["mine@elsewhere"]' "$tk/.claude/settings.json" >/dev/null || fail "the user's own plugin is gone from the settings"
echo "ok: an edit to the settings while the hooks are recorded or cleaned up, or to a plugin key of the user's or of Himmel's or a marketplace address, stays out of the install commit"

tn="$work/trial-record"; new_trial "$tn" jq
cat > "$work/late-jq/jq" <<STUB
#!/usr/bin/env bash
if [ ! -e "$work/edited-record" ] && grep -qxF .claude/settings.local.json "$tn/.worktreeinclude" 2>/dev/null; then
  : > "$work/edited-record"; echo record-notes.txt >> "$tn/.worktreeinclude"
fi
exec "$real_jq" "\$@"
STUB
chmod +x "$work/late-jq/jq"
out_tn=$(PATH="$work/late-jq:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tn" --commit-install 2>&1) || fail "the install failed (record): $out_tn"
[ -e "$work/edited-record" ] || fail "fixture: the edit while the installer recorded its write did not happen: $out_tn"
if git -C "$tn" cat-file -e HEAD:.worktreeinclude 2>/dev/null; then fail "the install commit swept in an edit made while the installer recorded its own write"; fi
grepq "$out_tn" "left out of the install commit.* .worktreeinclude" || fail "the output does not name .worktreeinclude: $out_tn"
echo "ok: an edit made while the installer records its own write stays out of the install commit"

tc="$work/trial-critics"; new_trial "$tc" critics
nocodex=$(scrub_path "$PATH" codex)
PATH="$nocodex" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tc" >/dev/null 2>&1 || fail "the install failed (critics)"
overlay="$tc/scripts/cr/critics.local.json"
[ -f "$overlay" ] || fail "fixture: no reviewer file was written without codex"
jq '.mine = 1' "$overlay" > "$work/overlay.json" && cp "$work/overlay.json" "$overlay"
out_tc=$(PATH="$nocodex" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tc" --commit-install 2>&1) || fail "the repeat failed (critics): $out_tc"
[ "$(git -C "$tc" log --oneline | wc -l)" -eq 1 ] || fail "the repeat committed the user's edit to the reviewer file: $out_tc"
grepq "$out_tc" "sweep them in):.*scripts/cr/critics.local.json" || fail "the repeat does not name the reviewer file: $out_tc"
echo "ok: an edit to the seeded reviewer file between two runs is the user's"

fakeClone="$work/fake-himmel-clone"; mkdir -p "$fakeClone"
( cd "$repo_root" && git ls-files -z | tar --null -T - -cf - ) | tar -xf - -C "$fakeClone"
[ -f "$fakeClone/scripts/adopt.sh" ] || fail "fixture: scripts/adopt.sh did not land in the fake clone"

homeA2435="$work/home-2435a"; mkdir -p "$homeA2435"
set +e
outA2435=$( cd "$fakeClone" && HOME="$homeA2435" bash scripts/adopt.sh --scope project 2>&1 ); rcA2435=$?
set -e
[ "$rcA2435" -eq 0 ] || fail "case A: the documented adopter flow (adopt.sh --scope project run from inside the clone) should exit 0 (got rc=$rcA2435): $outA2435"
grepq "$outA2435" -i "already in place" \
  || fail "case A: expected a skip note, not silence or the self-copy cp abort (got: $outA2435)"
grepq "$outA2435" "are the same file" \
  && fail "case A: must NOT hit the self-copy cp error (got: $outA2435)"
echo "ok: case A the documented adopter flow (adopt.sh --scope project from inside the clone) completes rc=0 with a skip note, not the self-copy cp abort"

homeB2435="$work/home-2435b"; mkdir -p "$homeB2435"
set +e
outB2435=$(HOME="$homeB2435" bash "$fakeClone/scripts/adopt.sh" --scope project --target "$fakeClone" 2>&1); rcB2435=$?
set -e
[ "$rcB2435" -eq 0 ] || fail "case B: --target <the clone> (by-hand route) should exit 0 (got rc=$rcB2435): $outB2435"
grepq "$outB2435" -i "already in place" \
  || fail "case B: expected the skip note on the by-hand --target route too (got: $outB2435)"
echo "ok: case B the by-hand route (adopt.sh --scope project --target <clone>) hits the same guard"

diffTarget2435="$work/diff-target-2435"; mkdir -p "$diffTarget2435"
homeC2435="$work/home-2435c"; mkdir -p "$homeC2435"
set +e
outC2435=$(HOME="$homeC2435" bash "$fakeClone/scripts/adopt.sh" --scope project --target "$diffTarget2435" 2>&1); rcC2435=$?
set -e
[ "$rcC2435" -eq 0 ] || fail "negative control: a genuinely different --target should still succeed (got rc=$rcC2435): $outC2435"
[ -f "$diffTarget2435/scripts/worktree.sh" ] \
  || fail "negative control: the guard must not over-skip -- a genuinely different target should still get its portable core copied (missing $diffTarget2435/scripts/worktree.sh)"
grepq "$outC2435" -i "already in place" \
  && fail "negative control: a genuinely different target should NOT print the self-copy skip note (got: $outC2435)"
echo "ok: negative control a genuinely different --target still gets its portable core copied (the guard does not over-skip)"

page="$repo_root/docs/adoption-trail-levels.html"
[ -f "$page" ] || fail "$page not found"
grepq "$(cat "$page")" 'bash scripts/worktree.sh feat/try-himmel' \
  || fail "adoption-trail.html's starter walkthrough must tell the reader to run bash scripts/worktree.sh (the /worktree slash command does not exist in a --scope project install)"

wtpage_bare="$work/wtpage-origin.git"
git init -q --bare "$wtpage_bare" 2>/dev/null || git init -q --bare "$wtpage_bare"
wtpage="$work/wtpage-repo"; mkdir -p "$wtpage"
git init -q --initial-branch=main "$wtpage" 2>/dev/null || { git init -q "$wtpage"; git -C "$wtpage" symbolic-ref HEAD refs/heads/main || true; }
git -C "$wtpage" config user.email t@test.com
git -C "$wtpage" config user.name t
git -C "$wtpage" config commit.gpgsign false
printf 'base\n' > "$wtpage/README"
git -C "$wtpage" add README
git -C "$wtpage" commit -q -m base
git -C "$wtpage" branch -m main 2>/dev/null || true
git -C "$wtpage" remote add origin "$wtpage_bare"
git -C "$wtpage" push -q origin main
home1e="$work/home-1e"; mkdir -p "$home1e"
HOME="$home1e" bash "$adopt" --profile core --scope project --target "$wtpage" >/dev/null
[ -f "$wtpage/scripts/worktree.sh" ] || fail "starter install did not land scripts/worktree.sh"
[ -f "$wtpage/.claude/commands/worktree.md" ] && fail "precondition: a starter install must NOT ship the /worktree slash command (test assumption broken)"
set +e
out1e=$(cd "$wtpage" && bash scripts/worktree.sh feat/try-himmel 2>&1); rc1e=$?
set -e
[ "$rc1e" -eq 0 ] || fail "the page's documented command (bash scripts/worktree.sh feat/try-himmel) failed in a real starter install (rc=$rc1e): $out1e"
[ -d "$wtpage/.claude/worktrees/feat+try-himmel" ] \
  || fail "bash scripts/worktree.sh feat/try-himmel did not create .claude/worktrees/feat+try-himmel: $out1e"
echo "ok: the adoption page's starter-trail worktree step (bash scripts/worktree.sh) resolves and works in a real --scope project install"

home1f="$work/home-1f"; mkdir -p "$home1f"
proj1f="$work/proj1f"; mkdir -p "$proj1f"
out1f=$(HOME="$home1f" bash "$adopt" --profile core --scope project --target "$proj1f")
grepq "$out1f" "Machine-level footprint" \
  || fail "(b): adopt.sh did not print a machine-level footprint block"
grepq "$out1f" "qmd models + search index" \
  && fail "(b): footprint block lists the qmd models line without --with-qmd"
grepq "$out1f" "$home1f/.bun" \
  && fail "(b): footprint block lists the bun line without --with-qmd"
grepq "$out1f" "claude-hud/config.json" \
  || fail "(b): footprint block missing the claude-hud config line"
grepq "$out1f" "$home1f/.claude.json" \
  || fail "(b): footprint block missing the workspace-trust entry line"
grepq "$out1f" "plugins/cache" \
  || fail "(b): footprint block missing the plugin content cache line"
grepq "$out1f" "installed_plugins.json" \
  || fail "(b): footprint block missing the plugin install ledger"
echo "ok: (b) --scope project prints the machine-level footprint block before installing"

grepq "$out1f" "$HIMMEL_PROVENANCE_DIR" \
  || fail "F1: footprint block does not name the himmel state dir ($HIMMEL_PROVENANCE_DIR)"
grepq "$out1f" "backups" \
  || fail "F1: footprint block does not say the state dir holds the backups of overwritten files"
grepq "$out1f" "qmd-fork" \
  && fail "F1: footprint block names qmd-fork although bun is absent"
grepq "$out1f" "workspace-trust.*himmelctl" \
  || fail "F3: the workspace-trust line does not say it is himmelctl-only (a bare adopt.sh never writes it)"
bun1f="$work/bun1f"; mkdir -p "$bun1f"
printf '#!/usr/bin/env bash\nexit 0\n' > "$bun1f/bun"; chmod +x "$bun1f/bun"
out1fb=$(PATH="$bun1f:$work/bin:$qmd_free_path" HOME="$home1f" bash "$adopt" --profile core --scope project --target "$proj1f" --with-qmd --dry-run 2>&1)
grepq "$out1fb" "qmd-fork" \
  || fail "F1: with bun present the footprint block does not name qmd-fork"
grepq "$out1fb" "qmd models + search index" \
  || fail "(b): --with-qmd footprint block missing the qmd models line"
echo "ok: F1/F3 footprint names the himmel state dir (+ qmd-fork with bun) and words the trust line accurately"

grepq "$out1f" "plugins/marketplaces" \
  || fail "R1: footprint block does not name the marketplace clones dir"
grepq "$out1f" "known_marketplaces.json" \
  || fail "R1: footprint block does not name the global marketplace registry"
echo "ok: R1 footprint names the marketplace clones dir and the global registry"

grepq "$out1fb" "qmd/index.yml" \
  || fail "S1: with bun present the footprint block does not name the qmd collection registry (qmd/index.yml)"
echo "ok: S1 footprint names the qmd collection registry when bun is present"

nodebin1g="$work/nodebin1g"; mkdir -p "$nodebin1g"
ln -sf "$(PATH="$saved_path" command -v node)" "$nodebin1g/node"
printf '#!/usr/bin/env bash\nexit 0\n' > "$nodebin1g/npm"; chmod +x "$nodebin1g/npm"
home1g="$work/home-1g"; mkdir -p "$home1g"
proj1g="$work/proj1g"; mkdir -p "$proj1g"
prov1g="$work/prov1g"
out1g=$(PATH="$nodebin1g:$work/bin:$qmd_free_path" HOME="$home1g" HIMMEL_PROVENANCE_DIR="$prov1g" bash "$adopt" --profile core --scope project --target "$proj1g")
bundle1g="$prov1g/uninstall/bundle.json"
[ -f "$bundle1g" ] \
  || fail "(4): a bare adopt.sh run did not write a standalone uninstall bundle ($bundle1g absent)"
[ "$(jq -r '.marker' "$bundle1g")" = "himmel-standalone-uninstaller/1" ] \
  || fail "(4): $bundle1g has the wrong marker"
[ -f "$prov1g/uninstall/standalone.js" ] \
  || fail "(4): the bundle is missing standalone.js (the delete-the-clone fallback entry point)"
[ -f "$prov1g/uninstall/scripts/uninstall.sh" ] \
  || fail "(4): the bundle is missing scripts/uninstall.sh"
grepq "$out1g" "the fallback still works" \
  || fail "(4): adopt.sh did not print the delete-the-clone fallback line"
grepq "$out1g" "$prov1g/uninstall/standalone.js uninstall" \
  || fail "(4): the printed fallback command does not point at the standalone bundle"
grepq "$out1g" "run from the adopted project directory.*$proj1g" \
  || fail "F2: the printed uninstall line does not say to run it from the adopted project directory ($proj1g)"
echo "ok: (4) a bare adopt.sh run writes the same standalone uninstall bundle himmelctl's PATH-shim step builds"

proj2="$work/proj2"; mkdir -p "$proj2/.claude"
printf '%s' '{"permissions":{"allow":["Bash(ls)"]},"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash /pre/existing.sh"}]}]}}' > "$proj2/.claude/settings.json"
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$proj2" >/dev/null
[ "$(jq -r '.permissions.allow[0]' "$proj2/.claude/settings.json")" = "Bash(ls)" ] || fail "merge dropped existing permissions"
[ "$(jq '.hooks.PreToolUse | length' "$proj2/.claude/settings.json")" = "5" ] || fail "merge expected 5 PreToolUse hooks (1 existing + 4)"
echo "ok: merge preserves existing keys + hooks"

route_ledger="$work/route-ledger.jsonl"; export HIMMEL_ROUTE_LEDGER="$route_ledger"
nodebin_r="$work/nodebin-r"; mkdir -p "$nodebin_r"
ln -sf "$(PATH="$saved_path" command -v node)" "$nodebin_r/node"
printf '#!/usr/bin/env bash\nexit 0\n' > "$nodebin_r/npm"; chmod +x "$nodebin_r/npm"
no_codex_path="$nodebin_r:$work/bin:$(scrub_path "$saved_path" codex qmd bun npm node uv pipx)"
route_judge=$("$nodebin_r/node" "$repo_root/scripts/lanes/route.mjs" ask --kind judge --no-lanes)
want_model=$(printf '%s' "$route_judge" | jq -r '.model'); want_effort=$(printf '%s' "$route_judge" | jq -r '.effort')
[ -n "$want_model" ] && [ "$want_model" != null ] || fail "R1: the router gave no judge model to compare the overlay with"

proj_r="$work/proj-r"; mkdir -p "$proj_r"
PATH="$no_codex_path" HOME="$base_home" HIMMEL_PROVENANCE_DIR="$work/prov-r" bash "$adopt" --profile core --scope project --target "$proj_r" >/dev/null
ov="$proj_r/scripts/cr/critics.local.json"
[ -f "$ov" ] || fail "R1: no Claude-only overlay was seeded on a PATH with no codex"
[ "$(jq -r '.panel[] | select(.slug=="claude") | .model' "$ov")" = "$want_model" ] \
  || fail "R1: the overlay model is not the router's judge model $want_model (got $(jq -r '.panel[] | select(.slug=="claude") | .model' "$ov"))"
[ "$(jq -r '.panel[] | select(.slug=="claude") | .effort' "$ov")" = "$want_effort" ] \
  || fail "R1: the overlay effort is not the router's judge effort $want_effort"
echo "ok: R1 the Claude-only overlay writes the router's model and effort for a judge"

printf 'process.stdout.write(JSON.stringify({ model: "stub-routed-model", effort: "high" }));\n' > "$work/route-stub.mjs"
proj_r2="$work/proj-r2"; mkdir -p "$proj_r2"
PATH="$no_codex_path" HOME="$base_home" HIMMEL_PROVENANCE_DIR="$work/prov-r2" ADOPT_ROUTE_MJS="$work/route-stub.mjs" bash "$adopt" --profile core --scope project --target "$proj_r2" >/dev/null
[ "$(jq -r '.panel[] | select(.slug=="claude") | .model' "$proj_r2/scripts/cr/critics.local.json")" = "stub-routed-model" ] \
  || fail "R2: the overlay did not take the model the stubbed router named, so a copy is still pinned"
echo "ok: R2 the overlay model follows the router, not a pinned copy"

printf 'process.exit(3);\n' > "$work/route-fail.mjs"
proj_r3="$work/proj-r3"; mkdir -p "$proj_r3"
set +e
out_r3=$(PATH="$no_codex_path" HOME="$base_home" HIMMEL_PROVENANCE_DIR="$work/prov-r3" ADOPT_ROUTE_MJS="$work/route-fail.mjs" bash "$adopt" --profile core --scope project --target "$proj_r3" 2>&1)
set -e
[ ! -e "$proj_r3/scripts/cr/critics.local.json" ] || fail "R3: an overlay was written although the router named no model"
grepq "$out_r3" "route.mjs gave no model" || fail "R3: the refusal does not name the router (got: $out_r3)"
echo "ok: R3 a router that names no model seeds no overlay and says so"
unset HIMMEL_ROUTE_LEDGER
