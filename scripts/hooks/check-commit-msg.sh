#!/usr/bin/env bash
# Validates commit message format.
# Required: conventional commit  type[(scope)]: message, when project_mode_conventional says so
# Skips: merge commits and revert commits. fixup/squash skip only the shape check.

# Resolve the message file, and FAIL CLOSED when there is not one.
# A wiring with `pass_filenames: false` never hands the hook the message path:
# `$1` is empty, `cat ""` fails to stderr underneath pre-commit's own "Passed"
# line, COMMIT_MSG is empty and the gate would exit 0 on every commit, including
# messages that are not conventional commits at all. Silence plus rc=0 is how a
# gate certifies nothing for months, so an unreadable message is a rejection
# naming the wiring, never a pass. The .git/COMMIT_EDITMSG fallback keeps the
# hook working under any other wiring that invokes it with no argument.
#
# --ticket-optional (before the file) skips only the ticket requirement, as
# TICKET_ID_REQUIRED=0 does, so a CI caller exempting an external author does
# not depend on an environment value. git and pre-commit pass only the file.
#
# --attest-refuse (before the file, in any order with --ticket-optional) turns the
# attestation-trailer WARNING below into a refusal. Only himmel's own
# .pre-commit-config.yaml sets it; adopter hooks and CI's commit-range replay
# (scripts/ci/check-commit-range.sh) run without it and only warn.
[ "${BASH_SOURCE[0]}" != "$0" ] || COMMIT_GATE_MODE=""
TICKET_OPTIONAL=0
ATTEST_REFUSE=0
TITLE_OF=commit
while [ $# -gt 0 ]; do
  case "$1" in
    --ticket-optional) TICKET_OPTIONAL=1; shift ;;
    --attest-refuse) ATTEST_REFUSE=1; shift ;;
    --pull-request) TITLE_OF=pull-request; shift ;;
    *) break ;;
  esac
done
COMMIT_MSG_FILE="${1:-}"
if [ -z "${COMMIT_MSG_FILE}" ]; then
  COMMIT_MSG_FILE=$(git rev-parse --git-path COMMIT_EDITMSG 2>/dev/null || true)
fi
if [ -z "${COMMIT_MSG_FILE}" ] || [ ! -f "${COMMIT_MSG_FILE}" ] || [ ! -r "${COMMIT_MSG_FILE}" ]; then
  echo "COMMIT REJECTED: the commit-msg hook received no readable message file." >&2
  echo "  \$1 was '${1:-}'; the .git/COMMIT_EDITMSG fallback resolved to '${COMMIT_MSG_FILE:-<none>}'." >&2
  echo "  This is a HOOK WIRING fault, not a bad message. Check that the" >&2
  echo "  conventional-commit-msg entry in .pre-commit-config.yaml does NOT set" >&2
  echo "  'pass_filenames: false' — that starves this hook of the message and" >&2
  echo "  made it certify every commit." >&2
  exit 1
fi
if ! COMMIT_MSG=$(< "${COMMIT_MSG_FILE}") 2>/dev/null; then
  echo "COMMIT REJECTED: could not read the commit-message file '${COMMIT_MSG_FILE}'." >&2
  echo "  This is a HOOK WIRING fault, not a bad message (see above)." >&2
  exit 1
fi
case "${BASH_SOURCE[0]}" in
  */*) SCRIPT_DIR="${BASH_SOURCE[0]%/*}" ;;
  *) SCRIPT_DIR=. ;;
esac
SCRIPT_DIR="$(CDPATH='' cd -- "${SCRIPT_DIR:-/}" && pwd)"

# shellcheck source=../lib/load-dotenv.sh
# shellcheck disable=SC1091
if [ -z "${COMMIT_GATE_MODE:-}" ] && . "$SCRIPT_DIR/../lib/load-dotenv.sh" 2>/dev/null; then
  load_dotenv TICKET_ID_REQUIRED TICKET_ID_PATTERN TICKET_ID_EXEMPT_AUTHORS JIRA_PROJECT_KEY TRACKER CONVENTIONAL_COMMITS || true
fi

warn_negative_existence_claims() {
  local msg="$1"
  local neg_re="we don't have|doesn't exist|isn't implemented|no [A-Za-z0-9_./-]+( [A-Za-z0-9_./-]+){0,3} found"
  # shellcheck disable=SC2016 # single-quoted on purpose — the backtick is a literal regex char, not an expansion
  local evidence_re='`[^`]+`|(^|[^A-Za-z0-9_.-])[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]*\.[A-Za-z0-9]+|(^|[^A-Za-z0-9_])(scripts|docs|src|lib|test|tests|marketplace|templates)/|rg |grep |JQL|gh '
  grep -Eiq "$neg_re" <<< "$msg" || return 0
  local lines=()
  local line
  while IFS= read -r line; do
    lines+=("$line")
  done <<EOF
$msg
EOF
  local n=${#lines[@]}
  local i=0
  while [ "$i" -lt "$n" ]; do
    local cur="${lines[$i]}"
    local phrase
    phrase=$(printf '%s\n' "$cur" | grep -Eio "$neg_re" 2>/dev/null | head -1)
    if [ -n "$phrase" ]; then
      local ctx="$cur"
      [ "$i" -gt 0 ] && ctx="${lines[$((i-1))]}
$ctx"
      [ "$((i+1))" -lt "$n" ] && ctx="$ctx
${lines[$((i+1))]}"
      local evidence
      evidence=$(printf '%s\n' "$ctx" | grep -Eo "$evidence_re" 2>/dev/null | head -1)
      if [ -z "$evidence" ]; then
        echo "WARN check-commit-msg: negative-existence claim (\"${phrase}\") — add a file path, command output, or Jira JQL next to this claim." >&2
      fi
    fi
    i=$((i + 1))
  done
}
warn_negative_existence_claims "${COMMIT_MSG}" || true

ATTEST_SEC_FIRED=0
ATTEST_PLAT_FIRED=0
warn_nonconforming_attestation_trailers() {
  local msg="$1"
  grep -Eiq '^[[:space:]]*(Security reviewed|Platforms tested):' <<< "$msg"
  [ $? -ne 1 ] || return 0

  local sec_skip_re='^[[:space:]]*\[skip security-review\]'
  local sec_token_re='(manual|claude-code-security-review|pr-review-toolkit|ad-hoc)([[:space:]]|$|[.,;])'
  local sec_trailer_re='^[[:space:]]*Security reviewed:'
  local sec_attest_re="${sec_trailer_re}[[:space:]]*${sec_token_re}"
  local sec_trailer_hit sec_skip_hit sec_attest_hit
  sec_trailer_hit=$(printf '%s\n' "$msg" | grep -iE "$sec_trailer_re")
  sec_skip_hit=$(printf '%s\n' "$msg" | grep -iE "$sec_skip_re")
  sec_attest_hit=$(printf '%s\n' "$msg" | grep -iE "$sec_attest_re")
  if [ -n "$sec_trailer_hit" ] && [ -z "$sec_skip_hit" ] && [ -z "$sec_attest_hit" ]; then
    ATTEST_SEC_FIRED=1
    echo "WARN check-commit-msg: 'Security reviewed:' trailer present but its token is not one of the four accepted (manual, claude-code-security-review, pr-review-toolkit, ad-hoc) — the pre-push gate will refuse this push." >&2
    echo "  Fix: Security reviewed: manual — <what you checked>" >&2
  fi

  local plat_skip_re='^[[:space:]]*\[skip platforms-check\]'
  local plat_token_re='(linux|macos|ubuntu|debian|fedora|arch|mac|darwin|posix)'
  local plat_trailer_re='^[[:space:]]*Platforms tested:'
  local plat_attest_re="${plat_trailer_re}[[:space:]]*${plat_token_re}([^[:alnum:]]|$)"
  local plat_trailer_hit plat_skip_hit plat_attest_hit
  plat_trailer_hit=$(printf '%s\n' "$msg" | grep -iE "$plat_trailer_re")
  plat_skip_hit=$(printf '%s\n' "$msg" | grep -iE "$plat_skip_re")
  plat_attest_hit=$(printf '%s\n' "$msg" | grep -iE "$plat_attest_re")
  if [ -n "$plat_trailer_hit" ] && [ -z "$plat_skip_hit" ] && [ -z "$plat_attest_hit" ]; then
    ATTEST_PLAT_FIRED=1
    echo "WARN check-commit-msg: 'Platforms tested:' trailer present but none of its lines names a recognised platform — the pre-push gate will refuse this push." >&2
    echo "  Fix: Platforms tested: linux" >&2
  fi
}
warn_nonconforming_attestation_trailers "${COMMIT_MSG}" || true

if [ "$TITLE_OF" = commit ] && git rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
  exit 0
fi

if [ "$ATTEST_REFUSE" -eq 1 ] && { [ "$ATTEST_SEC_FIRED" -eq 1 ] || [ "$ATTEST_PLAT_FIRED" -eq 1 ]; }; then
  if [ "$ATTEST_SEC_FIRED" -eq 1 ]; then
    echo "COMMIT REJECTED: 'Security reviewed:' trailer present but none of its lines starts with an accepted token (manual, claude-code-security-review, pr-review-toolkit, ad-hoc) — nothing was committed; fix the message and commit again." >&2
    echo "  Fix: Security reviewed: manual — <what you checked>" >&2
  fi
  if [ "$ATTEST_PLAT_FIRED" -eq 1 ]; then
    echo "COMMIT REJECTED: 'Platforms tested:' trailer present but none of its lines names a recognised platform — nothing was committed; fix the message and commit again." >&2
    echo "  Fix: Platforms tested: linux" >&2
  fi
  exit 1
fi

FIRST_LINE="${COMMIT_MSG%%$'\n'*}"
REVERT_RE='^Revert ".+"$'

if [[ "${FIRST_LINE}" =~ ${REVERT_RE} ]]; then
  REVERT_LINE=$(printf '%s\n' "${COMMIT_MSG}" | grep -E '^This reverts commit ([0-9a-fA-F]{40}|[0-9a-fA-F]{64})(\.|, reversing)$' | head -1)
  if [ -n "${REVERT_LINE}" ]; then
    REVERTED_HASH="${REVERT_LINE#This reverts commit }"
    REVERTED_HASH="${REVERTED_HASH%%[.,]*}"
    if git cat-file -e "${REVERTED_HASH}^{commit}" >/dev/null 2>&1; then
      exit 0
    fi
  fi
fi
case "${TITLE_OF}:${FIRST_LINE}" in
  commit:fixup!*|commit:squash!*) SKIP_CONVENTIONAL=1 ;;
  *) SKIP_CONVENTIONAL=0 ;;
esac

grep -Eqv '^#|^[[:space:]]*$' <<< "${COMMIT_MSG}"
if [ $? -eq 1 ] && [ "$TITLE_OF" = commit ]; then
  exit 0
fi

agent_session() {
  local v
  for v in CLAUDECODE CODEX_ADAPTER CODEX_THREAD_ID ANTIGRAVITY_AGENT T3_THREAD_ID T3_ACP_MCP_NODE; do
    [ -z "${!v:-}" ] || return 0
  done
  case "${ANTHROPIC_BASE_URL:-}" in
    https://api.z.ai|https://api.z.ai/*) return 0 ;;
  esac
  return 1
}

if [ "${SKIP_CONVENTIONAL}" -eq 0 ]; then
  if agent_session; then
    if ! awk '{ gsub(/<[^>]*>/, ""); $0 = tolower($0) }
        /^[[:space:]]*co-authored-by:.*(claude|opus|sonnet|haiku|fable|gpt|codex|gemini|glm)/ { hit = 1 }
        END { exit !hit }' <<< "${COMMIT_MSG}"; then
      if [ "$ATTEST_REFUSE" -eq 1 ]; then
        echo "COMMIT REJECTED: this commit comes from an agent session and its message has no 'Co-Authored-By:' trailer naming a model." >&2
        echo "  Fix: Co-Authored-By: <model name> <noreply@anthropic.com>" >&2
        exit 1
      fi
      echo "WARN check-commit-msg: agent-session commit without a 'Co-Authored-By:' trailer naming a model." >&2
    fi
  fi
fi

PROJECT_MODE_LIB="$SCRIPT_DIR/../lib/project-mode.sh"
# shellcheck source=../lib/project-mode.sh
# shellcheck disable=SC1091
if ! { [ -r "$PROJECT_MODE_LIB" ] && . "$PROJECT_MODE_LIB"; } 2>/dev/null; then
  echo "COMMIT REJECTED: the ticket gate's resolver is missing: ${PROJECT_MODE_LIB}" >&2
  echo "  Re-run himmel's scripts/adopt.sh on this repo to install it beside this hook." >&2
  exit 1
fi

CONVENTIONAL_RE='^(feat|fix|chore|docs|refactor|test|style|perf|ci|build|revert)(\([^)]+\))?!?:[[:space:]]+[^[:space:]].+'

if [ "${SKIP_CONVENTIONAL}" -eq 0 ] && project_mode_conventional "$TITLE_OF" && [[ ! "${FIRST_LINE}" =~ ${CONVENTIONAL_RE} ]]; then
  echo ""
  echo "COMMIT REJECTED: message does not match conventional commit format."
  echo ""
  echo "  Required:  type(scope): message"
  echo "  Ticket:    required once you chose a ticket system; TICKET_ID_REQUIRED=0 opts out"
  echo ""
  echo "  Types: feat fix chore docs refactor test style perf ci build revert"
  echo "  This is Conventional Commits, the common standard: the history stays clear"
  echo "  and release notes can be made from it. Switch it off for this project:"
  echo "    himmelctl config set commit.conventional off"
  echo "  or keep it for pull requests only:"
  echo "    himmelctl config set commit.conventional pull-requests"
  echo ""
  echo "  Examples:"
  echo "    feat(auth): [#12] add JWT validation"
  echo "    fix(api): PROJECT-23 correct status code on 404"
  echo "    chore: [#13] update dependencies"
  echo ""
  echo "  Got: ${FIRST_LINE}"
  echo ""
  exit 1
fi

if ! PROJECT_MODE=${COMMIT_GATE_MODE:-$(project_mode_env)}; then
  echo "COMMIT REJECTED: the project mode is invalid (message above, from scripts/lib/project-mode.sh)." >&2
  exit 1
fi
IFS=$'\t' read -r PM_TRACKER _ PM_REQUIRED PM_PATTERN <<EOF
${PROJECT_MODE}
EOF
PM_TRACKER="${PM_TRACKER#TRACKER=}"
PM_REQUIRED="${PM_REQUIRED#TICKET_ID_REQUIRED=}"
PM_PATTERN="${PM_PATTERN#TICKET_ID_PATTERN=}"

if [ "${TICKET_OPTIONAL}" = 1 ]; then
  exit 0
fi
TICKET_REQUIRED_RAW="${PM_REQUIRED}"
case "${TICKET_REQUIRED_RAW}" in
  0|[Ff][Aa][Ll][Ss][Ee]|[Oo][Ff][Ff]|[Nn][Oo]) exit 0 ;;
  1|[Tt][Rr][Uu][Ee]|[Oo][Nn]|[Yy][Ee][Ss]) ;;
  *)
    echo "COMMIT REJECTED: invalid TICKET_ID_REQUIRED='${TICKET_REQUIRED_RAW}'. Use 1/true/on/yes or 0/false/off/no." >&2
    exit 1
    ;;
esac

if [ "${PM_TRACKER}" = none ] && [ -z "${PM_PATTERN}" ]; then
  echo "COMMIT REJECTED: TICKET_ID_REQUIRED=${TICKET_REQUIRED_RAW} with TRACKER=none is contradictory: tracker none has no ticket pattern, so nothing could be required." >&2
  echo "  Fix one: set TICKET_ID_REQUIRED=0 (or unset it; tracker none then defaults to 0)," >&2
  echo "  or choose a tracker (TRACKER=jira with JIRA_PROJECT_KEY, or TRACKER=local), or set TICKET_ID_PATTERN." >&2
  echo "  In CI, edit the TICKET_ID_REQUIRED line of each workflow that runs this hook." >&2
  exit 2
fi

AUTHOR_NAME="${TICKET_ID_AUTHOR:-${GIT_AUTHOR_NAME:-}}"
if [ -z "${AUTHOR_NAME}" ]; then
  AUTHOR_IDENT=$(git var GIT_AUTHOR_IDENT 2>/dev/null || true)
  AUTHOR_NAME=${AUTHOR_IDENT%% <*}
fi
EXEMPT_AUTHORS="${TICKET_ID_EXEMPT_AUTHORS:-dependabot[bot],dependabot}"
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
same_name() {
  local r=1
  [ -n "$1" ] && [ -n "$2" ] || return 1
  shopt -s nocasematch
  [[ "$1" == "$2" ]] && r=0
  shopt -u nocasematch
  [ "$r" -eq 0 ] && [ "$(lower "$1")" = "$(lower "$2")" ]
}
AUTHOR_EXEMPT=0
TRUSTED_AUTHOR_EXEMPT=0
OLD_IFS=$IFS
IFS=','
set -f
for EXEMPT_AUTHOR in $EXEMPT_AUTHORS; do
  EXEMPT_AUTHOR="${EXEMPT_AUTHOR#"${EXEMPT_AUTHOR%%[![:space:]]*}"}"
  EXEMPT_AUTHOR="${EXEMPT_AUTHOR%"${EXEMPT_AUTHOR##*[![:space:]]}"}"
  if same_name "$AUTHOR_NAME" "$EXEMPT_AUTHOR"; then
    AUTHOR_EXEMPT=1
  fi
  if same_name "${TICKET_ID_TRUSTED_AUTHOR:-}" "$EXEMPT_AUTHOR"; then
    TRUSTED_AUTHOR_EXEMPT=1
  fi
done
set +f
IFS=$OLD_IFS
if [ "$AUTHOR_EXEMPT" -eq 1 ] && { [ -z "${TICKET_ID_TRUSTED_AUTHOR+x}" ] || [ "$TRUSTED_AUTHOR_EXEMPT" -eq 1 ]; }; then
  exit 0
fi

TICKET_PATTERN="${PM_PATTERN}"

grep -Eq "${TICKET_PATTERN}" <<< "${COMMIT_MSG}"
rc=$?
if [ "$rc" -ne 0 ]; then
  if [ "$rc" -eq 2 ]; then
    echo "COMMIT REJECTED: invalid TICKET_ID_PATTERN regex: ${TICKET_PATTERN}" >&2
  elif [ "${PM_TRACKER}" = github ] && [ "${TICKET_PATTERN}" = "$(TICKET_ID_PATTERN='' TRACKER=github project_mode_id_pattern)" ]; then
    echo "Commit refused: it names no ticket." >&2
    echo "Your tickets are the GitHub issues of this project. Name one, like this:" >&2
    echo "  fix: the player no longer falls through the floor (#12)" >&2
    echo "No ticket yet? Ask your agent to make one." >&2
    ! agent_session || echo 'For the agent: "gh issue list" shows the open tickets, "gh issue create" makes a new one.' >&2
  else
    echo "COMMIT REJECTED: no ticket reference matched: ${TICKET_PATTERN}" >&2
    echo "  That is the only pattern in force. It is chosen in this order:" >&2
    echo "    1. TICKET_ID_PATTERN  — your own regex, if set" >&2
    echo "    2. JIRA_PROJECT_KEY   — gives PROJECT-123, if set" >&2
    echo "    3. #123               — himmel's own enumeration, the default when neither is set" >&2
    echo "  Get an #N from '/handover new-epic' or '/handover new-task' (it allocates the next free number)." >&2
    echo "  Opt out entirely with TICKET_ID_REQUIRED=0 in ~/.himmel/himmel.conf (every project on this machine) or the environment." >&2
    echo "  Merge commits, revert commits, and TICKET_ID_EXEMPT_AUTHORS are exempt." >&2
  fi
  exit 1
fi

exit 0
