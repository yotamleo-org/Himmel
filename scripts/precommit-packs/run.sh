#!/usr/bin/env bash
# Himmel adopter pre-commit packs runner (bash 3.2+; bash, git and gitleaks only for core).
# Usage: run.sh --stage pre-commit|commit-msg|pre-push [--pack core,hygiene,shell,privacy] [-- hook args]
# Configuration keys and pack contents: scripts/precommit-packs/README.md.

PACK_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
_extra="${HIMMEL_PACK_PATH_EXTRA-/opt/homebrew/bin:/usr/local/bin:${HOME:-/nonexistent}/.local/bin}"
[ -z "$_extra" ] || PATH="$PATH:$_extra"
if [ -r "$PACK_DIR/gitleaks.path" ]; then
  _hint="$(head -n 1 "$PACK_DIR/gitleaks.path" 2>/dev/null)"
  [ -z "$_hint" ] || PATH="$PATH:$_hint"
fi
export PATH

STAGE=""
PACKS_ARG=""
HOOK_ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --stage) STAGE="${2:-}"; shift 2 || shift ;;
    --stage=*) STAGE="${1#--stage=}"; shift ;;
    --pack|--packs) PACKS_ARG="${2:-}"; shift 2 || shift ;;
    --pack=*|--packs=*) PACKS_ARG="${1#*=}"; shift ;;
    --) shift; while [ $# -gt 0 ]; do HOOK_ARGS+=("$1"); shift; done ;;
    *) HOOK_ARGS+=("$1"); shift ;;
  esac
done
case "$STAGE" in
  pre-commit|commit-msg|pre-push) ;;
  *) echo "himmel pack: --stage must be pre-commit, commit-msg or pre-push (got '$STAGE')" >&2; exit 2 ;;
esac

say() { printf 'himmel pack: %s\n' "$*" >&2; }
rc=0
fail() { say "$*"; rc=1; }

TOP="$(git rev-parse --show-toplevel 2>/dev/null)" || { say "not inside a git work tree"; exit 1; }
[ -n "${GIT_INDEX_FILE:-}" ] || cd "$TOP" || exit 1

CFG_JSON="$TOP/.himmel/config.json"
CFG_CONF="$TOP/.himmel/packs.conf"

json_get() {
  local rest
  [ -f "$CFG_JSON" ] || return 0
  rest="$(tr '\n\r' '  ' < "$CFG_JSON" | sed -n -E "s/.*\"$1\"[[:space:]]*:[[:space:]]*(.*)/\1/p")"
  case "$rest" in
    \[*) printf '%s' "$rest" \
        | sed -n -E 's/^\[[[:space:]]*(("[^"]*"([[:space:]]*,[[:space:]]*"[^"]*")*)?)[[:space:]]*\].*/\1/p' \
        | sed -E -e 's/"[[:space:]]*,[[:space:]]*"/,/g' -e 's/^"//' -e 's/"$//' ;;
    \"*) printf '%s' "$rest" | sed -n -E 's/^"(([^"\\]|\\.)*)".*/\1/p' | sed -E 's#\\(["\\/])#\1#g' ;;
    *) printf '%s' "$rest" | sed -n -E 's/^([A-Za-z0-9_.-]*).*/\1/p' ;;
  esac
}
conf_get() {
  [ -f "$CFG_CONF" ] || return 0
  sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$CFG_CONF" | tail -n 1 | sed -e 's/[[:space:]]*$//'
}
cfg() {
  local v
  eval "v=\${$1:-}"
  [ -n "$v" ] || v="$(json_get "$2")"
  [ -n "$v" ] || v="$(conf_get "$3")"
  [ -n "$v" ] || v="$4"
  printf '%s' "$v"
}

PACKS="${PACKS_ARG:-$(cfg HIMMEL_PACKS packs packs core)}"
PROTECTED="$(cfg HIMMEL_PROTECTED_BRANCHES protectedBranches protectedBranches main,master)"
TICKET_REQUIRED="$(cfg HIMMEL_TICKET_REQUIRED ticketRequired ticket.required false)"
TICKET_PATTERN="$(cfg HIMMEL_TICKET_PATTERN ticketPattern ticket.pattern '[A-Z][A-Z0-9]*-[0-9]+')"
HYGIENE_MAX_KIB="$(cfg HIMMEL_HYGIENE_MAX_KIB hygieneMaxKiB hygiene.maxKiB 1024)"
EXTENDED="$(cfg HIMMEL_SHELL_EXTENDED_ANALYSIS extendedAnalysis shell.extendedAnalysis true)"

split_list() {
  local raw=() item
  IFS=$', \t\r\n' read -r -d '' -a raw <<< "$1" || true
  list=()
  for item in ${raw[@]+"${raw[@]}"}; do [ -z "$item" ] || list+=("$item"); done
}
split_list "$PACKS"
[ "${#list[@]}" -gt 0 ] || { say "no pack named in '$PACKS' (known: core, hygiene, shell, privacy)"; exit 1; }
pack_names=("${list[@]}")
split_list "$PROTECTED"
[ "${#list[@]}" -gt 0 ] || { say "no branch named in protectedBranches '$PROTECTED'"; exit 1; }
protected_names=("${list[@]}")
has_pack() { local name; for name in "${pack_names[@]}"; do [ "$name" != "$1" ] || return 0; done; return 1; }
for name in "${pack_names[@]}"; do
  case "$name" in
    core|hygiene|shell|privacy) ;;
    *) say "unknown pack '$name' (known: core, hygiene, shell, privacy)"; exit 1 ;;
  esac
done

core_install_hint() {
  case "$(uname -s 2>/dev/null)" in
    Darwin) echo "brew install gitleaks" ;;
    Linux) echo "install gitleaks from your package manager or https://github.com/gitleaks/gitleaks/releases" ;;
    *) echo "install gitleaks from https://github.com/gitleaks/gitleaks/releases" ;;
  esac
}

core_secret_scan() {
  if ! command -v gitleaks >/dev/null 2>&1; then
    fail "gitleaks not found on PATH ($PATH) — refusing to commit unscanned. Install it: $(core_install_hint)"
    return
  fi
  local cfgargs=() grc
  if [ -f "$TOP/.gitleaks.toml" ]; then cfgargs=(--config "$TOP/.gitleaks.toml")
  elif [ -f "$TOP/.himmel/gitleaks.toml" ]; then cfgargs=(--config "$TOP/.himmel/gitleaks.toml")
  else cfgargs=(--config "$PACK_DIR/gitleaks-default.toml"); fi
  if gitleaks git --help >/dev/null 2>&1; then
    gitleaks git --pre-commit --staged --redact --verbose --no-banner "${cfgargs[@]}" >&2 </dev/null
  else
    gitleaks protect --staged --redact --verbose --no-banner "${cfgargs[@]}" >&2 </dev/null
  fi
  grc=$?
  [ "$grc" -eq 0 ] || fail "gitleaks found a secret in the staged changes (or failed, rc=$grc); matches are redacted above. Remove the secret and restage."
}

core_conflict_markers() {
  local out marks grc
  out="$(env LC_ALL=C git -c core.whitespace=-blank-at-eol,-blank-at-eof,-space-before-tab,-indent-with-non-tab,-tab-in-indent,-cr-at-eol diff --cached --check 2>&1)"
  grc=$?
  [ "$grc" -ne 0 ] || return 0
  marks="$(printf '%s\n' "$out" | grep -E ':[0-9]+: leftover conflict marker$')"
  if [ -n "$marks" ]; then
    fail "conflict markers in staged changes:"
    printf '%s\n' "$marks" | head -n 20 >&2
  elif [ "$grc" -ne 2 ]; then
    fail "git could not check the staged changes for conflict markers (rc=$grc)"
    printf '%s\n' "$out" | head -n 20 >&2
  fi
}

core_hookspath() {
  local hp dir top_c common common_c
  hp="$(git config --type=path --get core.hooksPath 2>/dev/null)" || return 0
  [ -n "$hp" ] || return 0
  # shellcheck source=scripts/precommit-packs/canon.sh
  . "$PACK_DIR/canon.sh" 2>/dev/null || { [ "${HIMMEL_HOOKSPATH_STRICT:-0}" != 1 ] || fail "core.hooksPath is set but $PACK_DIR/canon.sh cannot be sourced"; return 0; }
  case "$hp" in /*) dir="$hp" ;; *) dir="$TOP/$hp" ;; esac
  if [ ! -d "$dir" ]; then
    fail "core.hooksPath '$hp' does not exist"
    return
  fi
  dir="$(_native_hooks_canon "$dir")"
  top_c="$(_native_hooks_canon "$TOP")"
  common="$(git rev-parse --git-common-dir 2>/dev/null)"
  case "$common" in /*) ;; *) common="$TOP/$common" ;; esac
  common_c="$(_native_hooks_canon "$common")"
  case "$dir/" in
    "$top_c"/*|"$common_c"/*) ;;
    *)
      if [ "${HIMMEL_HOOKSPATH_STRICT:-0}" = 1 ]; then
        fail "core.hooksPath resolves outside this repository ($dir)"
      else
        say "warning: core.hooksPath resolves outside this repository ($dir); its hooks apply to every repo that shares it"
      fi
      ;;
  esac
}

conventional() {
  local lib="$PACK_DIR/../scripts/lib"
  [ -r "$lib/project-mode.sh" ] || lib="$PACK_DIR/../lib"
  [ -r "$lib/project-mode.sh" ] && [ -r "$lib/load-dotenv.sh" ] || return 0
  # shellcheck source=scripts/lib/load-dotenv.sh
  # shellcheck source=scripts/lib/project-mode.sh
  ( . "$lib/load-dotenv.sh" && . "$lib/project-mode.sh" && load_dotenv CONVENTIONAL_COMMITS && project_mode_conventional )
}

core_commit_msg() {
  local file="${HOOK_ARGS[0]:-}" subject reverted
  if [ -z "$file" ] || [ ! -f "$file" ]; then
    fail "commit-msg: message file argument missing or unreadable ('$file')"
    return
  fi
  ! git rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 || return 0
  subject="$(sed -e '/^[[:space:]]*#/d' -e '/^[[:space:]]*$/d' "$file" | head -n 1)"
  case "$subject" in
    'Revert "'?*'"')
      reverted="$(sed -n -E 's/^This reverts commit ([0-9a-fA-F]{40}|[0-9a-fA-F]{64})(\.|, reversing)$/\1/p' "$file" | head -n 1)"
      [ -z "$reverted" ] || [ "$subject" != "Revert \"$(git cat-file commit "$reverted^{commit}" 2>/dev/null | sed -n '1,/^$/d;/./{p;q;}')\"" ] || return 0
      ;;
  esac
  case "$subject" in
    "fixup! "*|"squash! "*|"amend! "*) ;;
    *)
      if conventional && ! grep -Eq '^(feat|fix|docs|style|refactor|perf|test|build|ci|chore|revert)(\([^)]+\))?!?: .+' <<< "$subject"; then
        fail "commit message must be a conventional commit: type(scope): subject  (types: feat fix docs style refactor perf test build ci chore revert). Got: $subject"
        return
      fi
      ;;
  esac
  if [ "$TICKET_REQUIRED" = true ] && ! grep -Eq "$TICKET_PATTERN" <<< "$subject"; then
    fail "commit subject must carry a ticket id matching $TICKET_PATTERN. Got: $subject"
  fi
}

is_protected() {
  local b="$1" pat
  for pat in "${protected_names[@]}"; do
    # shellcheck disable=SC2254
    case "$b" in $pat) return 0 ;; esac
  done
  return 1
}

core_pre_push() {
  local lsha rref rsha branch kind
  while read -r _ lsha rref rsha; do
    [ -n "$rref" ] || continue
    saw_ref=1
    branch="${rref#refs/heads/}"
    [ "$branch" != "$rref" ] || continue
    is_protected "$branch" || continue
    kind="direct push"
    case "$lsha" in
      *[!0]*)
        case "$rsha" in
          ""|*[!0]*)
            git merge-base --is-ancestor "$rsha" "$lsha" 2>/dev/null
            [ $? -ne 1 ] || kind="force-push"
            ;;
        esac
        ;;
      *) kind="deletion" ;;
    esac
    fail "refusing $kind to protected branch '$branch' (protected: $PROTECTED). Push a topic branch and open a pull request."
  done
}

hygiene_pre_commit() {
  local tmp sizes meta path oid sz out limit
  case "$HYGIENE_MAX_KIB" in ''|*[!0-9]*) fail "hygiene.maxKiB must be a positive integer (got '$HYGIENE_MAX_KIB')"; return ;; esac
  limit=$((10#$HYGIENE_MAX_KIB * 1024))
  tmp="$(mktemp -t "himmel-hyg.XXXXXX")" || { fail "cannot create a scratch file (mktemp failed)"; return; }
  sizes="$(mktemp -t "himmel-hyg-sizes.XXXXXX")" || { rm -f "$tmp"; fail "cannot create a scratch file (mktemp failed)"; return; }
  if ! (
    set -o pipefail
    git diff --cached --raw -z --diff-filter=ACMRT --no-renames \
      | while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
          # shellcheck disable=SC2086 # git raw output is space-separated fields
          set -- $meta
          [ "$2" != 160000 ] || continue
          oid="$4"
          printf '%s %s\n' "$oid" "$(printf '%s' "$path" | tr '\n' '?')"
        done > "$tmp"
  ); then
    rm -f "$tmp" "$sizes"
    fail "hygiene: git could not list the staged files"
    return
  fi
  if ! git cat-file --batch-check='%(objectsize) %(rest)' < "$tmp" > "$sizes"; then
    rm -f "$tmp" "$sizes"
    fail "hygiene: git could not size the staged files"
    return
  fi
  while read -r sz path; do
    case "$sz" in
      '') continue ;;
      *[!0-9]*) fail "hygiene: git could not size a staged file ($sz $path)"; continue ;;
    esac
    if [ "$sz" -gt "$limit" ]; then
      fail "large staged file: $path is $((sz / 1024)) KiB (limit ${HYGIENE_MAX_KIB} KiB)"
    fi
  done < "$sizes"
  rm -f "$tmp" "$sizes"
  if ! out="$(git diff --cached --check 2>&1)"; then
    fail "whitespace problems in staged changes:"
    printf '%s\n' "$out" | grep -v '^+' | head -n 20 >&2
  fi
}

shell_pre_commit() {
  local blob out path size bad=0 first dir list sc_help
  local ext_flag=() shell_flag=()
  if ! command -v shellcheck >/dev/null 2>&1; then
    fail "shell pack: shellcheck not found on PATH — install it (brew install shellcheck / apt install shellcheck)"
    return
  fi
  blob="$(mktemp -t "himmel-shell-blob.XXXXXX")" || { fail "shell pack: cannot create a scratch file (mktemp failed)"; return; }
  out="$(mktemp -t "himmel-shell-out.XXXXXX")" || { rm -f "$blob"; fail "shell pack: cannot create a scratch file (mktemp failed)"; return; }
  list="$(mktemp -t "himmel-shell-list.XXXXXX")" || { rm -f "$blob" "$out"; fail "shell pack: cannot create a scratch file (mktemp failed)"; return; }
  if ! git diff --cached --name-only --diff-filter=ACMRT -z -- '*.sh' '*.bash' > "$list"; then
    rm -f "$blob" "$out" "$list"
    fail "shell pack: git could not list the staged files"
    return
  fi
  while IFS= read -r -d '' path; do
    case "$(git ls-files -s -- ":(literal)$path")" in 160000*|120000*) continue ;; esac
    if ! git show ":$path" > "$blob" 2>/dev/null; then
      say "shell pack: cannot read the staged $path"
      bad=1
      continue
    fi
    size="$(git cat-file -s ":$path" 2>/dev/null || echo 0)"
    ext_flag=()
    if sc_help="$(shellcheck --help 2>&1)" && grep -q 'extended-analysis' <<< "$sc_help"; then
      if [ "$EXTENDED" = false ] || [ "$size" -gt 32768 ]; then ext_flag=(--extended-analysis=false); fi
    fi
    first="$(head -n 1 "$blob")"
    case "$first" in "#!"*) shell_flag=() ;; *) shell_flag=(--shell=bash) ;; esac
    dir="$TOP/$(dirname "$path")"
    [ -d "$dir" ] || dir="$TOP"
    if ! (cd "$dir" && shellcheck ${ext_flag[@]+"${ext_flag[@]}"} ${shell_flag[@]+"${shell_flag[@]}"} --format=gcc - < "$blob") > "$out" 2>&1; then
      awk -v p="$path" 'index($0, "-:") == 1 { $0 = p substr($0, 2) } { print }' "$out" | head -n 20 >&2
      bad=1
    fi
  done < "$list"
  rm -f "$blob" "$out" "$list"
  [ "$bad" -eq 0 ] || fail "shellcheck reported problems in staged shell files"
}

privacy_pre_commit() {
  local gate="" cand
  for cand in "$PACK_DIR/leak-classes.sh" "$PACK_DIR/../scripts/guardrails/leak-classes.sh" "$PACK_DIR/../guardrails/leak-classes.sh" "$TOP/scripts/guardrails/leak-classes.sh"; do
    if [ -f "$cand" ]; then gate="$cand"; break; fi
  done
  if [ -z "$gate" ]; then fail "privacy pack: leak-classes.sh not found"; return; fi
  bash "$gate" --staged >&2 || fail "privacy pack: leak-class gate refused the staged changes"
}

case "$STAGE" in
  pre-commit)
    if has_pack core; then core_secret_scan; core_conflict_markers; core_hookspath; fi
    if has_pack hygiene; then hygiene_pre_commit; fi
    if has_pack shell; then shell_pre_commit; fi
    if has_pack privacy; then privacy_pre_commit; fi
    ;;
  commit-msg)
    if has_pack core; then core_commit_msg; fi
    ;;
  pre-push)
    if has_pack core; then
      saw_ref=0
      if [ ! -t 0 ]; then core_pre_push; fi
      if [ "${PRE_COMMIT:-}" = 1 ] && [ -n "${PRE_COMMIT_REMOTE_BRANCH:-}" ]; then
        core_pre_push <<< "$PRE_COMMIT_REMOTE_BRANCH ${PRE_COMMIT_TO_REF:-HEAD} $PRE_COMMIT_REMOTE_BRANCH ${PRE_COMMIT_FROM_REF:-0000000000000000000000000000000000000000}"
      elif [ "${PRE_COMMIT:-}" = 1 ] && [ "$saw_ref" = 0 ]; then
        fail "pre-push: PRE_COMMIT=1 without PRE_COMMIT_REMOTE_BRANCH, so the pushed branch is unknown"
      fi
    fi
    ;;
esac
exit "$rc"
