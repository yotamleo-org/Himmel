#!/usr/bin/env bash
# vault-autosync.sh — OPT-IN auto-commit + push for a luna-brain vault (LUNA_VAULT_AUTOSYNC=1); OFF → no commit, push or network; no remote → logged no-op.
# Commits THROUGH pre-commit, never --no-verify; a file the secret scan refuses is left out of the commit, alarmed on every run and ends the run with 1 (a rename rewritten so far that git no longer sees one is committed as a deletion: the new file stays out and is named, the old text stays in history).
# Stall and push-stall alerts go to LUNA_VAULT_ALERT_CMD once per episode; tool-state files are quarantined to LUNA_VAULT_QUARANTINE_DIR.
set -uo pipefail

log() { echo "[vault-autosync] $*"; }

_stall_file=""
_reason_file=""
_held_names=""
_held_first=""
_stall_clear() {
  [ -z "$_stall_file" ] || rm -f "$_stall_file"
  [ -z "$_reason_file" ] || rm -f "$_reason_file"
}
_settle() {
  _stall_clear
  [ -n "$_held_names" ] || return 0
  [ -z "$_reason_file" ] || printf 'gitleaks:%s\n' "$_held_first" | tr -c 'A-Za-z0-9._/:+\n-' '_' >"$_reason_file"
  _held_alarm
}
_end() {
  [ -z "$_held_names" ] || exit 1
  exit "$1"
}
_held_alarm() {
  [ -n "$_held_names" ] || return 0
  _send_alert "vault-autosync STALL: the secret scan refused these files in $REPO_ROOT, so they are left out of the commit and not backed up: $_held_names"
  return 0
}

_refused_files() {
  printf '%s\n' "$1" | sed -n -e 's/^In \(.*\) line [0-9]*:$/\1/p' -e 's/^File:[[:space:]]*//p'
}
_refusal_reason() {
  local r
  r="$(printf '%s\n' "$1" | grep -Eo '(\^-- |\[)SC[0-9]{4}' | head -n1 | grep -Eo 'SC[0-9]{4}')"
  [ -n "$r" ] || r="$(printf '%s\n' "$1" | sed -n 's/^RuleID:[[:space:]]*//p' | head -n1 | tr -c 'A-Za-z0-9._\n-' '_')"
  if [ -z "$r" ]; then
    r="$(printf '%s\n' "$1" | sed -n 's/^- exit code:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n1)"
    [ -z "$r" ] || r="exit code $r"
  fi
  printf '%s' "${r:-none reported}"
}
_stall_reason() {
  local hook file
  hook="$(printf '%s\n' "$1" | sed -n 's/^- hook id: //p' | head -n1)"
  file="$(_refused_files "$1" | head -n1)"
  [ -n "$_reason_file" ] || return 0
  printf '%s:%s\n' "${hook:-none}" "${file:-none}" | tr -c 'A-Za-z0-9._/:+\n-' '_' >"$_reason_file"
}

_tool_state() {
  case "/$1" in
    */Default/Preferences | */Default/Secure\ Preferences | */Local\ State | \
      */Default/Cache/* | */Default/Code\ Cache/* | */Default/GPUCache/* | */Default/*-journal) return 0 ;;
  esac
  return 1
}

_heal_tool_state() {
  local refused f stamp dest n=0
  local -a move=()
  refused="$(_refused_files "$1")"
  [ -n "$refused" ] || return 1
  while IFS= read -r f; do
    _tool_state "$f" || return 1
    ! git cat-file -e "HEAD:$f" 2>/dev/null || return 1
  done <<EOF
$refused
EOF
  while IFS= read -r -d '' f; do
    if _tool_state "$f" && ! git cat-file -e "HEAD:$f" 2>/dev/null; then move+=("$f"); fi
  done < <(git diff --cached --name-only -z)
  [ "${#move[@]}" -gt 0 ] || return 1
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  dest="${LUNA_VAULT_QUARANTINE_DIR:-${HOME:-/tmp}/.himmel/state/vault-quarantine}/$stamp"
  for f in "${move[@]}"; do
    mkdir -p "$dest/$(dirname "$f")" || return 1
    git rm -q --cached -- "$f" || return 1
    mv -- "$f" "$dest/$f" || return 1
    n=$((n + 1))
  done
  log "quarantined $n tool-state file(s) to $dest (a browser profile or tool state must not enter the vault)." >&2
  return 0
}

_is_lane() { [[ "$1" =~ $lane ]] && ! [[ "$1" =~ $churn ]]; }
_lane_load() {
  local hook="$REPO_ROOT/scripts/hooks/check-pr-lane-staged.sh"
  [ -f "$hook" ] && grep -q 'id: pr-lane-isolation' "$REPO_ROOT/.pre-commit-config.yaml" 2>/dev/null || return 1
  lane="$(sed -n "s/^lane='\(.*\)'\$/\1/p" "$hook")"
  churn="$(sed -n "s/^churn='\(.*\)'\$/\1/p" "$hook")"
  [ -n "$lane" ] && [ -n "$churn" ]
}
_unstage_pr_lane() {
  local lane churn list st p q names="" rc=0
  local -a held=()
  [ "$(git symbolic-ref -q HEAD)" = refs/heads/main ] || return 0
  _lane_load || return 0
  list="$(mktemp "${TMPDIR:-/tmp}/vault-lane.XXXXXX")" || return 1
  git diff --cached --name-status -M -z >"$list" || { rm -f "$list"; return 1; }
  while IFS= read -r -d '' st && IFS= read -r -d '' p; do
    q=""
    case "$st" in R*) IFS= read -r -d '' q ;; esac
    _is_lane "$p" || { [ -n "$q" ] && _is_lane "$q"; } || continue
    for p in "$p" ${q:+"$q"}; do
      held+=("$p")
      case "$p" in *[[:cntrl:]]*) p="$(printf '%q' "$p")" ;; esac
      names="${names:+$names, }$p"
    done
  done <"$list"
  if [ -n "$names" ]; then
    printf '%s\0' "${held[@]}" >"$list" &&
      git --literal-pathspecs reset -q --pathspec-from-file="$list" --pathspec-file-nul || rc=1
    [ "$rc" -ne 0 ] || log "left unstaged on main (PR lane, commit these on a branch): $names" >&2
  fi
  rm -f "$list"
  return "$rc"
}
_scan_staged() {
  gitleaks git --pre-commit --staged --redact --no-banner --log-level error --exit-code 77 \
    --report-format template --report-template "$1/template" --report-path "$1/report" >/dev/null 2>&1
}
_listed() {
  local want="$1" item
  shift
  for item in "$@"; do [ "$item" != "$want" ] || return 0; done
  return 1
}
_hold_refused() {
  local dir
  command -v gitleaks >/dev/null 2>&1 || return 1
  dir="$(git rev-parse --absolute-git-dir)/vault-autosync-scan" || return 1
  rm -rf "$dir" && mkdir "$dir" || return 1
  if _unstage_refused "$dir"; then
    rm -rf "$dir"
    return 0
  fi
  rm -rf "$dir"
  return 1
}
_unstage_refused() {
  local dir="$1" rc=0 f="" st p q names="" first=""
  local -a refused=() matched=() held=()
  printf '%s' '{{range .}}{{.File}}{{"\x00"}}{{end}}' >"$dir/template" || return 1
  _scan_staged "$dir" || rc=$?
  [ "$rc" -eq 77 ] || return 1
  while IFS= read -r -d '' f; do refused+=("$f"); done <"$dir/report"
  [ -z "$f" ] && [ "${#refused[@]}" -gt 0 ] || return 1
  git diff --cached --name-status -M -z >"$dir/staged" || return 1
  while IFS= read -r -d '' st && IFS= read -r -d '' p; do
    q=""
    case "$st" in R*) IFS= read -r -d '' q ;; esac
    f="${q:-$p}"
    _listed "$f" "${refused[@]}" || continue
    matched+=("$f")
    [ -n "$first" ] || first="$f"
    for f in "$p" ${q:+"$q"}; do
      held+=("$f")
      case "$f" in *[[:cntrl:]]*) f="$(printf '%q' "$f")" ;; esac
      names="${names:+$names, }$f"
    done
  done <"$dir/staged"
  for f in "${refused[@]}"; do
    _listed "$f" ${matched[@]+"${matched[@]}"} || return 1
  done
  printf '%s\0' "${held[@]}" >"$dir/held" &&
    git --literal-pathspecs reset -q --pathspec-from-file="$dir/held" --pathspec-file-nul || return 1
  _held_first="$first" _held_names="$names"
  _scan_staged "$dir"
}
_stage_all() { git add -A && _unstage_pr_lane; }
_nothing_staged() { git diff --cached --quiet; }
_operation_in_progress() {
  [ -n "$(git ls-files -u)" ] ||
    git rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 ||
    git rev-parse -q --verify CHERRY_PICK_HEAD >/dev/null 2>&1
}

_stall_note() {
  local out="$1" now first="" alerted="" thr hook file msg
  now="$(date +%s)"
  if [ -f "$_stall_file" ]; then
    { IFS= read -r first; IFS= read -r alerted; } <"$_stall_file"
  fi
  case "$first" in '' | *[!0-9]*)
    first="$now"
    alerted=""
    ;;
  esac
  printf '%s\n%s\n' "$first" "$alerted" >"$_stall_file"
  [ "$alerted" = "alerted" ] && return 0

  thr="${LUNA_VAULT_STALL_THRESHOLD_MIN:-30}"
  case "$thr" in '' | *[!0-9]*) thr=30 ;; esac
  thr=$((10#$thr))
  [ $((now - first)) -ge $((thr * 60)) ] || return 0

  hook="$(printf '%s\n' "$out" | sed -n 's/^- hook id: //p' | head -n1)"
  file="$(_refused_files "$out" | head -n1)"
  msg="vault-autosync STALL: commit refused (hook: ${hook:-none reported}, file: ${file:-none reported}, reason: $(_refusal_reason "$out")) for $(((now - first) / 60)) min in $REPO_ROOT - pending changes are not being committed."
  if _send_alert "$msg"; then printf '%s\nalerted\n' "$first" >"$_stall_file"; fi
  return 0
}

_send_alert() {
  local sink_rc=0
  log "$1" >&2
  if [ -z "${LUNA_VAULT_ALERT_CMD:-}" ]; then
    log "LUNA_VAULT_ALERT_CMD is not set - no operator alert sent." >&2
    return 1
  fi
  "$LUNA_VAULT_ALERT_CMD" "$1" || sink_rc=$?
  case "$sink_rc" in
    0) return 0 ;;
    77) log "alert sink refused - nothing sent, will retry next run." >&2 ;;
    *) log "alert sink failed - will retry next run." >&2 ;;
  esac
  return 1
}

_push_state() {
  awk -v b="$1" '$1 "" == b "" { print $2, $3, $4 }' "$_push_file" 2>/dev/null
}

_push_record() {
  local b="$1" kept=""
  shift
  if [ -e "$_push_file" ] && ! kept="$(awk -v b="$b" '$1 "" != b ""' "$_push_file")"; then
    log "cannot read $_push_file - left as it is." >&2
    return 1
  fi
  {
    [ -z "$kept" ] || printf '%s\n' "$kept"
    [ "$#" -eq 0 ] || echo "$b $*"
  } >"$_push_file.tmp"
  if [ -s "$_push_file.tmp" ]; then
    mv -f "$_push_file.tmp" "$_push_file"
  else
    rm -f "$_push_file.tmp" "$_push_file"
  fi
}

_branch_live() {
  [ "$1" = "$(git rev-parse --abbrev-ref HEAD)" ] || git show-ref -q --verify "refs/heads/$1"
}

_push_stall_note() {
  local since="" n="" alerted=""
  read -r since n alerted <<EOF
$(_push_state "$2")
EOF
  case "$n" in '' | *[!0-9]*)
    since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    n=0
    alerted=""
    ;;
  esac
  n=$((n + 1))
  _push_record "$2" "$since" "$n" ${alerted:+"$alerted"}
  [ "$alerted" != "alerted" ] && [ "$n" -ge 2 ] || return 0
  if _send_alert "vault-autosync STALL: push to $1/$2 failed $n times in a row since $since in $REPO_ROOT - commits are not reaching the remote. To fix: check out $2, pull the remote $2 (git pull --no-rebase --ff $1 $2), then push."; then
    _push_record "$2" "$since" "$n" alerted
  fi
  return 0
}

_sync_remote() {
  local remote="$1" branch="$2" up="refs/remotes/$1/$2" lane churn p blob mb restored=1
  local -a dropped=()
  [ "$(git symbolic-ref -q HEAD)" = "refs/heads/$branch" ] || return 0
  git fetch -q "$remote" || {
    log "fetch from $remote failed." >&2
    return 1
  }
  git rev-parse -q --verify "$up^{commit}" >/dev/null || return 0
  ! git merge-base --is-ancestor "$up" HEAD || return 0
  if [ "$branch" = main ] && _lane_load && mb="$(git merge-base HEAD "$up")"; then
    while IFS= read -r -d '' p; do
      _is_lane "$p" && [ -f "$p" ] && [ ! -L "$p" ] || continue
      blob="$(git rev-parse -q --verify "$up:$p" 2>/dev/null)" || continue
      [ "$blob" = "$(git hash-object --no-filters -- "$p")" ] || continue
      [ "$blob" != "$(git rev-parse -q --verify "$mb:$p" 2>/dev/null)" ] || continue
      if git cat-file -e "HEAD:$p" 2>/dev/null; then
        git --literal-pathspecs checkout -q HEAD -- "$p" || continue
      else
        rm -f -- "$p" || continue
      fi
      dropped+=("$p")
    done < <(git diff HEAD --name-only -z; git ls-files -o --exclude-standard -z)
  fi
  git merge -q --no-edit "$up" && return 0
  ! git rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 || git merge --abort >/dev/null 2>&1 || restored=0
  for p in ${dropped[@]+"${dropped[@]}"}; do
    [ ! -e "$p" ] || [ "$(git hash-object -- "$p")" = "$(git rev-parse -q --verify "HEAD:$p" 2>/dev/null)" ] || continue
    git cat-file blob "$up:$p" >"$p" || restored=0
  done
  if [ "$restored" = 1 ]; then
    log "merge of $up failed - aborted, the working tree is as it was." >&2
  else
    log "merge of $up failed and the working tree could not be fully restored - check git status." >&2
  fi
  return 1
}

_push() {
  local remote branch="${1:-}"
  remote="$(git remote | head -n1)"
  [ -n "$branch" ] || branch="$(git rev-parse --abbrev-ref HEAD)"
  if _sync_remote "$remote" "$branch" && git push "$remote" "$branch"; then
    [ ! -f "$_push_file" ] || _push_record "$branch"
    log "pushed to $remote/$branch."
    return 0
  fi
  log "push to $remote/$branch failed." >&2
  _push_stall_note "$remote" "$branch"
  return 1
}

_done_nothing_to_commit() {
  _settle
  log "$1"
  local branch rc=0 ahead=0 pushed=""
  if [ "$(git symbolic-ref -q HEAD)" = refs/heads/main ]; then
    ahead="$(git rev-list --count '@{upstream}..HEAD' 2>/dev/null)" || ahead=0
  fi
  if [ "$ahead" -gt 0 ]; then
    pushed=main
    _push main || rc=1
  fi
  [ -f "$_push_file" ] || _end "$rc"
  while read -r branch <&3; do
    [ "$branch" != "$pushed" ] || continue
    if _branch_live "$branch"; then
      _push "$branch" || rc=1
    else
      _push_record "$branch"
    fi
  done 3<<EOF
$(awk '{ print $1 }' "$_push_file")
EOF
  _end "$rc"
}

_flag="$(printf '%s' "${LUNA_VAULT_AUTOSYNC:-}" | tr '[:upper:]' '[:lower:]')"
case "$_flag" in
  1 | true | on | yes) ;;
  *)
    log "LUNA_VAULT_AUTOSYNC is off — no commit, no push, no network. (set LUNA_VAULT_AUTOSYNC=1 to enable)"
    exit 0
    ;;
esac

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || {
  log "not inside a git repo — nothing to sync."
  exit 0
}
cd "$REPO_ROOT" || exit 1
_stall_file="$(git rev-parse --git-dir 2>/dev/null)/vault-autosync-stall"
_reason_file="$(git rev-parse --git-dir 2>/dev/null)/vault-autosync-reason"
_push_file="$(git rev-parse --git-dir 2>/dev/null)/vault-autosync-push-stall"

if [ -f "$REPO_ROOT/.obsidian/community-plugins.json" ] && grep -q '"github-sync"' "$REPO_ROOT/.obsidian/community-plugins.json"; then
  log "Another sync tool is enabled for this vault. Automatic commits are off."
  exit 0
fi

if [ -z "$(git remote)" ]; then
  log "enabled but no remote is configured — nothing to push (no-op)."
  exit 0
fi

if [ -z "$(git status --porcelain)" ]; then
  _done_nothing_to_commit "working tree clean — nothing to commit."
fi

if [ ! -f "$REPO_ROOT/.single-writer" ]; then
  touch "$REPO_ROOT/.single-writer"
  log "created .single-writer (autosync commits to main; the flag is your opt-in)."
fi

if _operation_in_progress; then
  _msg="error: a merge or cherry-pick is in progress - nothing staged, committed or pushed."
  log "$_msg" >&2
  _stall_reason "$_msg"
  _stall_note "$_msg"
  exit 1
fi

if ! _stage_all; then
  log "staging failed — NOT committing or pushing." >&2
  exit 1
fi
if _nothing_staged; then
  _done_nothing_to_commit "nothing to commit outside the PR lane — no-op."
fi

_commit_out=""
_commit() {
  local rc
  _commit_out="$(git commit -q -m "chore: vault autosync" 2>&1)"
  rc=$?
  [ -z "$_commit_out" ] || printf '%s\n' "$_commit_out" >&2
  return "$rc"
}
if ! _commit; then
  if [ -z "$(git status --porcelain)" ]; then
    _done_nothing_to_commit "nothing to commit after hooks ran — no-op."
  fi
  if ! _stage_all; then
    log "staging failed — NOT committing or pushing." >&2
    exit 1
  fi
  if ! _commit; then
    if _nothing_staged; then
      _done_nothing_to_commit "nothing to commit after retry — no-op."
    fi
    _blocked=1
    if _heal_tool_state "$_commit_out"; then
      if _nothing_staged; then
        _done_nothing_to_commit "nothing left to commit after the quarantine — no-op."
      fi
      ! _commit || _blocked=0
    fi
    if [ "$_blocked" = 1 ] && _hold_refused; then
      if _nothing_staged; then
        _done_nothing_to_commit "nothing to commit beside the files the secret scan refused."
      fi
      ! _commit || _blocked=0
    fi
    if [ "$_blocked" = 1 ]; then
      log "commit BLOCKED by pre-commit (secret detected, or a hook keeps modifying files) — NOT pushing." >&2
      _stall_reason "$_commit_out"
      _stall_note "$_commit_out"
      _held_alarm
      exit 1
    fi
  fi
fi
_settle
log "committed."

_push
_end "$?"
