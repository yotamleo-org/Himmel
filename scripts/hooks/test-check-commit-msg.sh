#!/usr/bin/env bash
# Smoke test for scripts/hooks/check-commit-msg.sh.
# Exercises default-off compatibility, strict Jira/custom patterns, and exemptions.
set -uo pipefail

for _agent_var in $(compgen -e | grep -E '^(CODEX_|T3_)'); do unset "$_agent_var"; done
unset CLAUDECODE ANTIGRAVITY_AGENT HERMES_ENGINE ANTHROPIC_BASE_URL

HOOKS="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HOOKS/check-commit-msg.sh"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HOOKS/../lib/fixture-tempdir.sh"
R=$(fixture_mktemp_dir) || exit 1
CFG=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$R" "$CFG"' EXIT
isolate_station_config() { export HIMMEL_CONFIG_DIR="$CFG" HIMMELCTL_CACHE_DIR="$CFG"; }
isolate_station_config
git -C "$R" init -q
git -C "$R" config user.email t@t
git -C "$R" config user.name t
MSG="$R/COMMIT_MSG"

run_gate() {
  local message="$1"
  shift
  printf '%s\n' "$message" > "$MSG"
  ( cd "$R" && env -u TICKET_ID_REQUIRED -u TICKET_ID_PATTERN \
      -u TICKET_ID_EXEMPT_AUTHORS -u TICKET_ID_AUTHOR -u TICKET_ID_TRUSTED_AUTHOR -u JIRA_PROJECT_KEY \
      "$@" bash "$SCRIPT" "$MSG" )
}

failures=0
expect_rc() {
  local name="$1" want="$2" message="$3"
  shift 3
  local rc=0
  run_gate "$message" "$@" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq "$want" ]; then
    printf '  PASS  %s\n' "$name"
  else
    printf '  FAIL  %s (rc=%s, want %s)\n' "$name" "$rc" "$want"
    failures=$((failures + 1))
  fi
}

expect_rc "default ON rejects a ticketless message (adopter defaults)" 1 "chore: no ticket id here"
expect_rc "default ON accepts #N" 0 "chore: [#12] wire the thing"
expect_rc "default ON rejects #N inside a longer token (CSS colour)" 1 \
  "chore: use #123abc for the border"
expect_rc "default ON accepts a bracketed #N" 0 "chore: [#12] wire the thing"
expect_rc "default ON accepts a trailing-colon #N" 0 "chore: #12: wire the thing"
expect_rc "default ON accepts a bare #N at end of subject" 0 "chore: wire the thing #12"
expect_rc "Jira posture does not accept bare #N" 1 "chore: [#12] wire the thing" \
  JIRA_PROJECT_KEY=ACME
expect_rc "Jira posture accepts PROJECT-N without TICKET_ID_REQUIRED" 0 \
  "chore: ACME-2442 wire the thing" JIRA_PROJECT_KEY=ACME
expect_rc "explicit opt-out keeps ticket optional" 0 "feat: add feature" TICKET_ID_REQUIRED=0
expect_rc "mixed-case False opts out (twin parity)" 0 "feat: add feature" TICKET_ID_REQUIRED=False
expect_rc "mixed-case True still requires a ticket (twin parity)" 1 "feat: add feature" \
  TICKET_ID_REQUIRED=True
expect_rc "mixed-case True accepts a ticketed message (twin parity)" 0 "feat: [#12] add feature" \
  TICKET_ID_REQUIRED=True
expect_rc "an unrecognised TICKET_ID_REQUIRED fails closed" 1 "feat: [#12] add feature" \
  TICKET_ID_REQUIRED=maybe
expect_rc "malformed conventional commit still rejects" 1 "not conventional"
expect_rc "garbage rejected under explicit opt-out" 1 "not conventional" TICKET_ID_REQUIRED=0
expect_rc "garbage rejected under Jira posture" 1 "not conventional" \
  TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME
optout_out=$(run_gate "chore: no ticket id here" 2>&1)
case "$optout_out" in
  *"Opt out entirely with TICKET_ID_REQUIRED=0 in ~/.himmel/himmel.conf"*)
    printf '  PASS  %s\n' "ticket opt-out hint names ~/.himmel/himmel.conf" ;;
  *)
    printf '  FAIL  %s\n' "ticket opt-out hint names ~/.himmel/himmel.conf"
    failures=$((failures + 1)) ;;
esac
expect_rc "strict Jira mode rejects missing ticket" 1 "feat: add feature" \
  TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME
expect_rc "strict Jira mode accepts PROJECT-N" 0 "feat: ACME-42 add feature" \
  TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME
expect_rc "custom regex supports no-Jira #N tickets" 0 "fix: close #73" \
  TICKET_ID_REQUIRED=1 'TICKET_ID_PATTERN=#[0-9]+'
expect_rc "no configured pattern falls back to #N and rejects" 1 "feat: add feature" \
  TICKET_ID_REQUIRED=1
expect_rc "no configured pattern falls back to #N and accepts" 0 "feat: [#7] add feature" \
  TICKET_ID_REQUIRED=1
expect_rc "invalid custom regex fails closed" 1 "feat: [ add feature" \
  TICKET_ID_REQUIRED=1 'TICKET_ID_PATTERN=['
expect_rc "fake merge subject is not exempt" 1 "Merge branch 'main'" \
  TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME
expect_rc "bare revert subject is not exempt" 1 'Revert "feat: add feature"' \
  TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME
git -C "$R" commit -q --allow-empty -m "feat: add feature"
REVERTED_SHA=$(git -C "$R" rev-parse HEAD)
expect_rc "Git-generated revert of a real commit is exempt" 0 \
  "Revert \"feat: add feature\"

This reverts commit ${REVERTED_SHA}." \
  TICKET_ID_REQUIRED=1
expect_rc "fabricated-hash revert shape falls through and is rejected" 1 \
  $'Revert "feat: add feature"\n\nThis reverts commit 0123456789abcdef0123456789abcdef01234567.' \
  TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME

BASE_BRANCH=$(git -C "$R" symbolic-ref --short HEAD)
printf 'base\n' > "$R/file"
git -C "$R" add file
git -C "$R" commit -q -m base
git -C "$R" checkout -q -b side
printf 'side\n' > "$R/file"
git -C "$R" commit -q -am side
git -C "$R" checkout -q "$BASE_BRANCH"
printf 'main\n' > "$R/file"
git -C "$R" commit -q -am main
git -C "$R" merge side >/dev/null 2>&1 || true
expect_rc "real merge is exempt" 0 "Merge branch 'side'" TICKET_ID_REQUIRED=1
git -C "$R" merge --abort

git -C "$R" checkout -q -b clean-side
printf 'clean\n' > "$R/clean-file"
git -C "$R" add clean-file
git -C "$R" commit -q -m clean
git -C "$R" checkout -q "$BASE_BRANCH"
git -C "$R" merge -q --no-ff --no-edit clean-side
MERGED_SHA=$(git -C "$R" rev-parse HEAD)
git -C "$R" revert --no-edit -m 1 HEAD >/dev/null
MERGE_REVERT_MSG=$(git -C "$R" log -1 --format=%B)
case "$MERGE_REVERT_MSG" in
  'Revert "'*"This reverts commit ${MERGED_SHA}"*) ;;
  *)
    printf '  FAIL  %s\n' "fixture: git revert -m 1 wrote no revert message for the merge"
    failures=$((failures + 1)) ;;
esac
expect_rc "Git-generated revert of a merge is exempt" 0 "$MERGE_REVERT_MSG" \
  TICKET_ID_REQUIRED=1
expect_rc "revert of a merge that names no existing commit is rejected" 1 \
  "${MERGE_REVERT_MSG/$MERGED_SHA/${MERGED_SHA//?/b}}" \
  TICKET_ID_REQUIRED=1

expect_rc "dependabot author is exempt locally" 0 "chore: bump dependency" \
  TICKET_ID_REQUIRED=1 'TICKET_ID_AUTHOR=dependabot[bot]'
expect_rc "trusted human blocks spoofed bot author" 1 "chore: bump dependency" \
  TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME 'TICKET_ID_AUTHOR=dependabot[bot]' TICKET_ID_TRUSTED_AUTHOR=human
expect_rc "trusted bot and bot author are exempt" 0 "chore: bump dependency" \
  TICKET_ID_REQUIRED=1 'TICKET_ID_AUTHOR=dependabot[bot]' 'TICKET_ID_TRUSTED_AUTHOR=dependabot[bot]'
expect_rc "custom author exemption list is data-driven" 0 "chore: generated update" \
  TICKET_ID_REQUIRED=1 TICKET_ID_AUTHOR=release-bot TICKET_ID_EXEMPT_AUTHORS=release-bot
touch "$R/dependabotb"
expect_rc "glob-matching file in cwd does not break the bot exemption" 0 "chore: bump dependency" \
  TICKET_ID_REQUIRED=1 'TICKET_ID_AUTHOR=dependabot[bot]'
rm -f "$R/dependabotb"
expect_rc "fixup without ticket rejects in strict mode" 1 "fixup! feat: add feature" \
  TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME
expect_rc "fixup carrying ticket passes strict mode" 0 "fixup! feat: ACME-42 add feature" \
  TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME

printf 'TICKET_ID_REQUIRED=1\nJIRA_PROJECT_KEY=ENVKEY\n' > "$R/.env"
expect_rc "primary .env supplies strict mode and Jira key" 0 "docs: ENVKEY-9 update docs"
expect_rc "live env overrides the primary .env" 0 "docs: no ticket needed" TICKET_ID_REQUIRED=0
rm -f "$R/.env"

printf 'TICKET_ID_REQUIRED=1\nJIRA_PROJECT_KEY=CONFKEY\n' > "$CFG/himmel.conf"
expect_rc "redirected himmel.conf is the config the hook reads (accepts its key)" 0 "docs: CONFKEY-9 update docs"
expect_rc "redirected himmel.conf is the config the hook reads (rejects another key)" 1 "docs: ACME-9 update docs"
rm -f "$CFG/himmel.conf"
expect_rc "without a himmel.conf the default #N posture applies" 0 "docs: [#9] update docs"

expect_warn() {
  local name="$1" want_rc="$2" want_warn="$3" message="$4"
  shift 4
  local out rc=0
  out=$(run_gate "$message" "$@" 2>&1) || rc=$?
  local has_warn=0
  local warn_hit
  warn_hit=$(printf '%s' "$out" | grep -o "WARN" 2>/dev/null)
  [ -n "$warn_hit" ] && has_warn=1
  if [ "$rc" -eq "$want_rc" ] && [ "$has_warn" -eq "$want_warn" ]; then
    printf '  PASS  %s\n' "$name"
  else
    printf '  FAIL  %s (rc=%s want %s; warn=%s want %s)\n' "$name" "$rc" "$want_rc" "$has_warn" "$want_warn"
    failures=$((failures + 1))
  fi
}

expect_warn "bare negative claim warns, rc unchanged" 0 1 \
  "feat: add feature

We don't have this handled yet." TICKET_ID_REQUIRED=0
expect_warn "claim with adjacent path evidence is silent" 0 0 \
  "feat: add feature

We don't have this handled yet.
See scripts/hooks/check-commit-msg.sh for details." TICKET_ID_REQUIRED=0
expect_warn "no claim is silent" 0 0 \
  "feat: add feature

Everything here works as expected." TICKET_ID_REQUIRED=0

expect_warn "non-conforming Security reviewed token warns" 0 1 \
  "chore: add feature

Security reviewed: yes" TICKET_ID_REQUIRED=0
NONCONFORMING_OUT=$(run_gate "chore: add feature

Security reviewed: yes" TICKET_ID_REQUIRED=0 2>&1)
if printf '%s' "$NONCONFORMING_OUT" | grep -i 'manual' >/dev/null \
   && printf '%s' "$NONCONFORMING_OUT" | grep -i 'claude-code-security-review' >/dev/null \
   && printf '%s' "$NONCONFORMING_OUT" | grep -i 'pr-review-toolkit' >/dev/null \
   && printf '%s' "$NONCONFORMING_OUT" | grep -i 'ad-hoc' >/dev/null \
   && printf '%s' "$NONCONFORMING_OUT" | grep -i 'pre-push gate' >/dev/null; then
  printf '  PASS  %s\n' "non-conforming Security reviewed warning names the four tokens and the pre-push gate"
else
  printf '  FAIL  %s\n' "non-conforming Security reviewed warning names the four tokens and the pre-push gate"
  failures=$((failures + 1))
fi
expect_warn "conforming Security reviewed token is silent" 0 0 \
  "chore: add feature

Security reviewed: manual — checked the diff" TICKET_ID_REQUIRED=0
expect_warn "absent Security reviewed line is silent" 0 0 \
  "chore: add feature" TICKET_ID_REQUIRED=0
expect_warn "empty Platforms tested value warns" 0 1 \
  "chore: add feature

Platforms tested:" TICKET_ID_REQUIRED=0
expect_warn "non-empty Platforms tested value is silent" 0 0 \
  "chore: add feature

Platforms tested: linux" TICKET_ID_REQUIRED=0

expect_warn "skip security-review marker silences a non-conforming token" 0 0 \
  "chore: add feature

Security reviewed: yes
[skip security-review]" TICKET_ID_REQUIRED=0
expect_warn "skip platforms-check marker silences an empty value" 0 0 \
  "chore: add feature

Platforms tested:
[skip platforms-check]" TICKET_ID_REQUIRED=0
expect_warn "a later conforming Security reviewed line silences an earlier bad one" 0 0 \
  "chore: add feature

Security reviewed: yes
Security reviewed: manual — checked the diff" TICKET_ID_REQUIRED=0
expect_warn "a later non-empty Platforms tested line silences an earlier empty one" 0 0 \
  "chore: add feature

Platforms tested:
Platforms tested: linux" TICKET_ID_REQUIRED=0

MALFORMED_RC=0
MALFORMED_OUT=$( ( cd "$R" && env -u TICKET_ID_REQUIRED -u TICKET_ID_PATTERN \
    -u TICKET_ID_EXEMPT_AUTHORS -u TICKET_ID_AUTHOR -u TICKET_ID_TRUSTED_AUTHOR -u JIRA_PROJECT_KEY \
    bash "$SCRIPT" "$R/no-such-commit-msg-file" ) 2>&1 ) || MALFORMED_RC=$?
MALFORMED_WARN_HIT=$(printf '%s' "$MALFORMED_OUT" | grep -o "WARN" 2>/dev/null)
MALFORMED_REJECTED_HIT=$(printf '%s' "$MALFORMED_OUT" | grep -o "COMMIT REJECTED" 2>/dev/null)
if [ "$MALFORMED_RC" -ne 0 ] && [ -n "$MALFORMED_REJECTED_HIT" ] && [ -z "$MALFORMED_WARN_HIT" ]; then
  printf '  PASS  %s\n' "malformed input (missing commit-msg file) fails CLOSED"
else
  printf '  FAIL  %s (rc=%s, rejected-present=%s, warn-present=%s)\n' "malformed input (missing commit-msg file) fails CLOSED" \
    "$MALFORMED_RC" "$([ -n "$MALFORMED_REJECTED_HIT" ] && echo 1 || echo 0)" "$([ -n "$MALFORMED_WARN_HIT" ] && echo 1 || echo 0)"
  failures=$((failures + 1))
fi

DIR_RC=0
DIR_OUT=$( ( cd "$R" && env -u TICKET_ID_REQUIRED -u TICKET_ID_PATTERN \
    -u TICKET_ID_EXEMPT_AUTHORS -u TICKET_ID_AUTHOR -u TICKET_ID_TRUSTED_AUTHOR -u JIRA_PROJECT_KEY \
    bash "$SCRIPT" "$R" ) 2>&1 ) || DIR_RC=$?
DIR_REJECTED_HIT=$(printf '%s' "$DIR_OUT" | grep -o "COMMIT REJECTED" 2>/dev/null)
if [ "$DIR_RC" -ne 0 ] && [ -n "$DIR_REJECTED_HIT" ]; then
  printf '  PASS  %s\n' "a \$1 naming a directory fails CLOSED"
else
  printf '  FAIL  %s (rc=%s, rejected-present=%s)\n' "a \$1 naming a directory fails CLOSED" \
    "$DIR_RC" "$([ -n "$DIR_REJECTED_HIT" ] && echo 1 || echo 0)"
  failures=$((failures + 1))
fi

PRIMARY_POSTURE=$(
  unset HIMMEL_CONFIG_DIR HIMMELCTL_CACHE_DIR
  cd "$HOOKS" || exit 0
  # shellcheck disable=SC1091
  . "$HOOKS/../lib/load-dotenv.sh" 2>/dev/null &&
    load_dotenv JIRA_PROJECT_KEY TICKET_ID_PATTERN TICKET_ID_REQUIRED >/dev/null 2>&1
  printf '%s\t%s\t%s' "${JIRA_PROJECT_KEY:-}" "${TICKET_ID_PATTERN:-}" "${TICKET_ID_REQUIRED:-}"
)
PRIMARY_KEY=${PRIMARY_POSTURE%%	*}
PRIMARY_REST=${PRIMARY_POSTURE#*	}
PRIMARY_PATTERN=${PRIMARY_REST%%	*}
PRIMARY_REQUIRED=${PRIMARY_REST#*	}
PRIMARY_REQUIRED_NORM=$(printf '%s' "$PRIMARY_REQUIRED" | tr '[:upper:]' '[:lower:]')
PRIMARY_JIRA_DRIVEN=0
case "$PRIMARY_REQUIRED_NORM" in
  0|false|off|no) ;;
  *) [ -n "$PRIMARY_KEY" ] && [ -z "$PRIMARY_PATTERN" ] && PRIMARY_JIRA_DRIVEN=1 ;;
esac
if [ "$PRIMARY_JIRA_DRIVEN" -eq 1 ]; then
  expect_repo_rc() {
    local name="$1" want="$2" rc=0
    printf '%s\n' "$3" > "$MSG"
    ( cd "$HOOKS" && env -u HIMMEL_CONFIG_DIR -u HIMMELCTL_CACHE_DIR bash "$SCRIPT" "$MSG" ) >/dev/null 2>&1 || rc=$?
    if [ "$rc" -eq "$want" ]; then
      printf '  PASS  %s\n' "$name"
    else
      printf '  FAIL  %s (rc=%s, want %s)\n' "$name" "$rc" "$want"
      failures=$((failures + 1))
    fi
  }
  expect_repo_rc "this repo's real .env posture still accepts ${PRIMARY_KEY}-N" 0 \
    "chore: ${PRIMARY_KEY}-2442 real posture"
  expect_repo_rc "this repo's real .env posture still rejects a ticketless message" 1 \
    "chore: no ticket id here"
else
  printf '  SKIP  primary .env is not JIRA_PROJECT_KEY-driven (no key, or TICKET_ID_PATTERN / TICKET_ID_REQUIRED=0 overrides it)\n'
fi

G=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$R" "$G" "$CFG"' EXIT
git -C "$G" init -q
git -C "$G" remote add origin https://github.com/o/r
expect_mode_rc() {
  local name="$1" want="$2" grep_for="$3" dir="$4" message="$5" out rc=0
  shift 5
  printf '%s\n' "$message" > "$MSG"
  out=$( ( cd "$dir" && env -u TICKET_ID_REQUIRED -u TICKET_ID_PATTERN \
      -u TICKET_ID_EXEMPT_AUTHORS -u TICKET_ID_AUTHOR -u TICKET_ID_TRUSTED_AUTHOR -u JIRA_PROJECT_KEY \
      -u TRACKER -u FORGE -u JIRA_API_TOKEN -u JIRA_EMAIL -u JIRA_BASE_URL \
      "$@" bash "$SCRIPT" "$MSG" ) 2>&1 ) || rc=$?
  if [ "$rc" -eq "$want" ] && { [ -z "$grep_for" ] || [[ "$out" == *"$grep_for"* ]]; }; then
    printf '  PASS  %s\n' "$name"
  else
    printf '  FAIL  %s (rc=%s, want %s; output: %s)\n' "$name" "$rc" "$want" "$out"
    failures=$((failures + 1))
  fi
}
expect_mode_rc "github origin + JIRA_PROJECT_KEY, no Jira creds, accepts PROJECT-N" 0 "" \
  "$G" "chore: ACME-1 wire the thing" JIRA_PROJECT_KEY=ACME
expect_mode_rc "github origin + JIRA_PROJECT_KEY, no Jira creds, rejects a ticketless message" 1 \
  "no ticket reference matched: ACME-[0-9]+" "$G" "chore: no ticket id here" JIRA_PROJECT_KEY=ACME
expect_mode_rc "FORGE=local-git on a github origin is refused with the resolver's I8 message" 1 \
  "local-git refused" "$G" "chore: ACME-1 wire the thing" JIRA_PROJECT_KEY=ACME FORGE=local-git
expect_mode_rc "TRACKER=jira with no key is refused" 1 "JIRA_PROJECT_KEY is not set" \
  "$R" "chore: [#12] wire the thing" TRACKER=jira
expect_mode_rc "TRACKER=none makes the ticket optional" 0 "" "$R" "chore: no ticket id here" TRACKER=none
expect_mode_rc "TRACKER=none + TICKET_ID_REQUIRED=1 is refused, never a silent pass" 2 \
  "TICKET_ID_REQUIRED=1 with TRACKER=none" "$R" "chore: no ticket id here" TRACKER=none TICKET_ID_REQUIRED=1
expect_mode_rc "TRACKER=none + TICKET_ID_REQUIRED=yes is refused too (any truthy spelling)" 2 \
  "TRACKER=none" "$R" "chore: [#12] wire the thing" TRACKER=none TICKET_ID_REQUIRED=yes
expect_mode_rc "TRACKER=none + TICKET_ID_REQUIRED=0 still passes" 0 "" \
  "$R" "chore: no ticket id here" TRACKER=none TICKET_ID_REQUIRED=0
expect_mode_rc "TRACKER=none + required + an explicit TICKET_ID_PATTERN still gates on it" 1 \
  "no ticket reference matched: A-[0-9]+" "$R" "chore: no ticket id here" TRACKER=none TICKET_ID_REQUIRED=1 "TICKET_ID_PATTERN=A-[0-9]+"
expect_mode_rc "tracker local accepts the LOCAL-N prefix" 0 "" "$R" "chore: LOCAL-7 wire the thing"
expect_mode_rc "tracker local rejects a prefix glued to a word (NOTLOCAL-7)" 1 "" "$R" "chore: NOTLOCAL-7 wire the thing"
expect_mode_rc "a multi-line TICKET_ID_PATTERN is refused, never cut to its first line" 1 "multi-line" \
  "$R" "chore: A-1 wire the thing" "TICKET_ID_PATTERN=A-[0-9]+"$'\n'"B-[0-9]+"
expect_mode_rc "a multi-line TICKET_ID_REQUIRED fails closed, never drops the pattern" 1 "TICKET_ID_REQUIRED" \
  "$R" "chore: no ticket id here" JIRA_PROJECT_KEY=ACME "TICKET_ID_REQUIRED=1"$'\n'"x"
expect_mode_rc "a TAB in TICKET_ID_REQUIRED fails closed, never shifts the pattern" 1 "TICKET_ID_REQUIRED" \
  "$R" "chore: no ticket id here" JIRA_PROJECT_KEY=ACME "TICKET_ID_REQUIRED=1"$'\t'"x"
NOLIB=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$R" "$G" "$NOLIB" "$CFG"' EXIT
mkdir -p "$NOLIB/hooks"
cp "$SCRIPT" "$NOLIB/hooks/check-commit-msg.sh"
printf 'chore: [#12] wire the thing\n' > "$MSG"
NOLIB_RC=0
NOLIB_OUT=$( ( cd "$R" && bash "$NOLIB/hooks/check-commit-msg.sh" "$MSG" ) 2>&1 ) || NOLIB_RC=$?
case "$NOLIB_RC:$NOLIB_OUT" in
  1:*project-mode.sh*adopt.sh*) printf '  PASS  %s\n' "a missing project-mode.sh fails CLOSED naming the file and the fix" ;;
  *)
    printf '  FAIL  %s (rc=%s, output: %s)\n' "a missing project-mode.sh fails CLOSED naming the file and the fix" "$NOLIB_RC" "$NOLIB_OUT"
    failures=$((failures + 1))
    ;;
esac

mkdir -p "$R/rel/hooks" "$R/rel/lib"
cp "$SCRIPT" "$R/rel/hooks/"
cp "$HOOKS/../lib/load-dotenv.sh" "$HOOKS/../lib/project-mode.sh" "$R/rel/lib/"
expect_rel() {
  local name="$1" want="$2" message="$3" says="${4:-}" rc=0 out
  printf '%s\n' "$message" > "$MSG"
  out=$( ( cd "$R" && env -u TICKET_ID_REQUIRED -u TICKET_ID_PATTERN \
      -u TICKET_ID_EXEMPT_AUTHORS -u TICKET_ID_AUTHOR -u TICKET_ID_TRUSTED_AUTHOR -u JIRA_PROJECT_KEY \
      CDPATH=. bash rel/hooks/check-commit-msg.sh "$MSG" ) 2>&1 ) || rc=$?
  case "$rc:$out" in
    *project-mode.sh*) ;;
    "$want":*"$says"*) printf '  PASS  %s\n' "$name"; return 0 ;;
  esac
  printf '  FAIL  %s (rc=%s, want %s, output: %s)\n' "$name" "$rc" "$want" "$out"
  failures=$((failures + 1))
}
expect_rel "relative call, CDPATH exported, a ticketed message passes" 0 "chore: [#12] wire the thing"
expect_rel "relative call, CDPATH exported, a ticketless message is refused for the ticket" 1 "chore: no ticket id here" "no ticket reference matched"

expect_flag_rc() {
  local name="$1" want="$2" message="$3"
  shift 3
  local rc=0
  printf '%s\n' "$message" > "$MSG"
  ( cd "$R" && env -u TICKET_ID_REQUIRED -u TICKET_ID_PATTERN \
      -u TICKET_ID_EXEMPT_AUTHORS -u TICKET_ID_AUTHOR -u TICKET_ID_TRUSTED_AUTHOR -u JIRA_PROJECT_KEY \
      "$@" bash "$SCRIPT" --ticket-optional "$MSG" ) >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq "$want" ]; then
    printf '  PASS  %s\n' "$name"
  else
    printf '  FAIL  %s (rc=%s, want %s)\n' "$name" "$rc" "$want"
    failures=$((failures + 1))
  fi
}
expect_flag_rc "--ticket-optional accepts a ticketless message under a required Jira posture" 0 \
  "chore: no ticket id here" TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME
expect_flag_rc "--ticket-optional accepts a ticketless message with tracker none forced on" 0 \
  "chore: no ticket id here" TRACKER=none TICKET_ID_REQUIRED=1
expect_flag_rc "--ticket-optional still rejects a non-conventional message" 1 \
  "not conventional" TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME
expect_rc "without the flag the same ticketless message is still rejected" 1 \
  "chore: no ticket id here" TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME

BAD='Security reviewed: outbound write is one PR comment'
GOOD='Security reviewed: ad-hoc — reason'
PBAD='Platforms tested: yes'
PGOOD='Platforms tested: linux'
run_gate_args() {
  local message="$1"
  shift
  printf '%s\n' "$message" > "$MSG"
  ( cd "$R" && env -u TICKET_ID_PATTERN -u TICKET_ID_EXEMPT_AUTHORS -u TICKET_ID_AUTHOR -u TICKET_ID_TRUSTED_AUTHOR \
      -u JIRA_PROJECT_KEY TICKET_ID_REQUIRED=0 bash "$SCRIPT" "$@" "$MSG" )
}
expect_args() {
  local name="$1" want="$2" has="$3" lacks="$4" message="$5" out rc=0 ok=1
  shift 5
  out=$(run_gate_args "$message" "$@" 2>&1) || rc=$?
  [ "$rc" -eq "$want" ] || ok=0
  if [ "$has" != "-" ]; then case "$out" in *"$has"*) ;; *) ok=0 ;; esac; fi
  if [ "$lacks" != "-" ]; then case "$out" in *"$lacks"*) ok=0 ;; esac; fi
  if [ "$ok" -eq 1 ]; then
    printf '  PASS  %s\n' "$name"
  else
    printf '  FAIL  %s (rc=%s, want %s; holds [%s], lacks [%s]): %s\n' "$name" "$rc" "$want" "$has" "$lacks" "$out"
    failures=$((failures + 1))
  fi
}
expect_args "refuse mode: a bad Security reviewed token is refused" 1 \
  "COMMIT REJECTED: 'Security reviewed:' trailer present" "no readable message file" \
  "chore: add feature

$BAD" --attest-refuse
expect_args "refuse mode: a bad Platforms tested value is refused" 1 \
  "COMMIT REJECTED: 'Platforms tested:'" "no readable message file" \
  "chore: add feature

$PBAD" --attest-refuse
expect_args "refuse mode: a [skip security-review] marker exempts" 0 - - \
  "chore: add feature

$BAD
[skip security-review]" --attest-refuse
expect_args "refuse mode: a bad line beside a conforming one passes (any line conforms)" 0 - - \
  "chore: add feature

$BAD
$GOOD" --attest-refuse
expect_args "refuse mode: a conforming trailer pair passes" 0 - "COMMIT REJECTED" \
  "chore: add feature

$PGOOD
$GOOD" --attest-refuse
expect_args "flags parse as --ticket-optional --attest-refuse" 1 \
  "COMMIT REJECTED: 'Security reviewed:'" "no readable message file" \
  "chore: add feature

$BAD" --ticket-optional --attest-refuse
expect_args "flags parse as --attest-refuse --ticket-optional" 1 \
  "COMMIT REJECTED: 'Security reviewed:'" "no readable message file" \
  "chore: add feature

$BAD" --attest-refuse --ticket-optional
expect_args "both flags, a conforming message passes" 0 - "no readable message file" \
  "chore: add feature

$GOOD" --attest-refuse --ticket-optional
RM=$(fixture_mktemp_dir) || exit 1
git -C "$RM" init -q
git -C "$RM" config user.email t@t
git -C "$RM" config user.name t
git -C "$RM" -c commit.gpgsign=false commit -q --allow-empty -m "chore: base"
git -C "$RM" rev-parse HEAD > "$RM/.git/MERGE_HEAD"
printf '%s\n' "chore: merge

$BAD" > "$RM/MSG"
rc=0
( cd "$RM" && env TICKET_ID_REQUIRED=0 bash "$SCRIPT" --attest-refuse "$RM/MSG" ) >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 0 ]; then printf '  PASS  %s\n' "refuse mode: MERGE_HEAD present skips the refusal"; else printf '  FAIL  %s (rc=%s)\n' "refuse mode: MERGE_HEAD present skips the refusal" "$rc"; failures=$((failures + 1)); fi
rm -rf "$RM"
expect_warn "no flag: a bad Security reviewed token still warns and passes" 0 1 \
  "chore: add feature

$BAD" TICKET_ID_REQUIRED=0
expect_warn "no flag: a conforming Security reviewed token and Platforms tested are silent" 0 0 \
  "chore: add feature

$GOOD
$PGOOD" TICKET_ID_REQUIRED=0
expect_warn "no flag: an unrecognised Platforms tested value warns" 0 1 \
  "chore: add feature

$PBAD" TICKET_ID_REQUIRED=0
PBAD_OUT=$(run_gate "chore: add feature

$PBAD" TICKET_ID_REQUIRED=0 2>&1)
case "$PBAD_OUT" in
  *"WARN check-commit-msg: 'Platforms tested:'"*) printf '  PASS  %s\n' "the platforms warning names the trailer" ;;
  *) printf '  FAIL  %s\n' "the platforms warning names the trailer"; failures=$((failures + 1)) ;;
esac

MT_TRAILER='Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>'
mt_repo() {
  local d
  d=$(fixture_mktemp_dir) || exit 1
  git -C "$d" init -q
  git -C "$d" config user.email t@t
  git -C "$d" config user.name t
  git -C "$d" config commit.gpgsign false
  git -C "$d" commit -q --allow-empty -m "chore: base"
  printf '%s' "$d"
}
mt_expect() {
  local name="$1" want="$2" repo="$3" message="$4" rc=0
  shift 4
  printf '%s\n' "$message" > "$repo/MSG"
  ( cd "$repo" && env TICKET_ID_REQUIRED=0 "$@" bash "$SCRIPT" --attest-refuse "$repo/MSG" ) >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq "$want" ]; then printf '  PASS  %s\n' "$name"; else printf '  FAIL  %s (rc=%s, want %s)\n' "$name" "$rc" "$want"; failures=$((failures + 1)); fi
}
MTR=$(mt_repo)
mt_expect "MT1 CLAUDECODE, no trailer: refused" 1 "$MTR" "chore: add feature" CLAUDECODE=1
mt_expect "MT1 CLAUDECODE, model trailer: accepted" 0 "$MTR" "chore: add feature

$MT_TRAILER" CLAUDECODE=1
mt_expect "MT2 no agent env, no trailer: accepted" 0 "$MTR" "chore: add feature"
mt_expect "MT3 CODEX_THREAD_ID, no trailer: refused" 1 "$MTR" "chore: add feature" CODEX_THREAD_ID=x
mt_expect "MT3 CODEX_THREAD_ID, GPT trailer: accepted" 0 "$MTR" "chore: add feature

Co-Authored-By: GPT-6.2 <x>" CODEX_THREAD_ID=x
mt_expect "MT3 CODEX_THREAD_ID, human trailer: refused" 1 "$MTR" "chore: add feature

Co-Authored-By: Alice <a@b>" CODEX_THREAD_ID=x
mt_expect "MT4 ANTIGRAVITY_AGENT, no trailer: refused" 1 "$MTR" "chore: add feature" ANTIGRAVITY_AGENT=1
mt_expect "MT4 ANTIGRAVITY_AGENT, Gemini trailer: accepted" 0 "$MTR" "chore: add feature

Co-Authored-By: Gemini 4 <x>" ANTIGRAVITY_AGENT=1
mt_expect "MT5 T3_THREAD_ID, no trailer: refused" 1 "$MTR" "chore: add feature" T3_THREAD_ID=x
mt_expect "MT5 T3_ACP_MCP_NODE, no trailer: refused" 1 "$MTR" "chore: add feature" T3_ACP_MCP_NODE=x
mt_expect "MT5 HERMES_ENGINE, no trailer: refused" 1 "$MTR" "chore: add feature" HERMES_ENGINE=x
mt_expect "MT5 z.ai base URL, no trailer: refused" 1 "$MTR" "chore: add feature" ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic
mt_expect "MT5 other base URL, no trailer: accepted" 0 "$MTR" "chore: add feature" ANTHROPIC_BASE_URL=https://example.invalid
git -C "$MTR" rev-parse HEAD > "$MTR/.git/MERGE_HEAD"
mt_expect "MT6 CLAUDECODE, MERGE_HEAD present, no trailer: accepted" 0 "$MTR" "chore: merge" CLAUDECODE=1
rm -f "$MTR/.git/MERGE_HEAD"
MT_SHA=$(git -C "$MTR" rev-parse HEAD)
mt_expect "MT7 CLAUDECODE, valid Revert, no trailer: accepted" 0 "$MTR" "Revert \"chore: base\"

This reverts commit $MT_SHA." CLAUDECODE=1
mt_expect "MT8 CLAUDECODE, fixup!, no trailer: accepted" 0 "$MTR" "fixup! feat: x" CLAUDECODE=1
mt_expect "MT8 CLAUDECODE, amended message, no trailer: refused" 1 "$MTR" "feat: x" CLAUDECODE=1
printf '%s\n' "chore: add feature" > "$MTR/MSG"
MT_WARN_RC=0
( cd "$MTR" && env TICKET_ID_REQUIRED=0 CLAUDECODE=1 bash "$SCRIPT" "$MTR/MSG" ) >/dev/null 2>&1 || MT_WARN_RC=$?
if [ "$MT_WARN_RC" -eq 0 ]; then printf '  PASS  %s\n' "MT9 without --attest-refuse a missing trailer passes"; else printf '  FAIL  %s (rc=%s)\n' "MT9 without --attest-refuse a missing trailer passes" "$MT_WARN_RC"; failures=$((failures + 1)); fi
rm -rf "$MTR"

MT_GEN='Generated-by: scripts/graphify/graph-publish.sh'
mt_commit() {
  local name="$1" want="$2" repo="$3" message="$4" rc=0 out
  shift 4
  out=$( cd "$repo" && env TICKET_ID_REQUIRED=0 CLAUDECODE=1 git commit -q --only -m "$message" -- "$@" 2>&1 ) || rc=1
  if [ "$rc" -eq "$want" ]; then printf '  PASS  %s\n' "$name"; else printf '  FAIL  %s (rc=%s, want %s): %s\n' "$name" "$rc" "$want" "$out"; failures=$((failures + 1)); fi
}
MTH=$(mt_repo)
mkdir -p "$MTH/.git/hooks"
printf '%s\n' '#!/bin/sh' "exec bash \"$SCRIPT\" --attest-refuse \"\$1\"" > "$MTH/.git/hooks/commit-msg"
chmod +x "$MTH/.git/hooks/commit-msg"
mkdir -p "$MTH/graphify-out"
printf '{}\n' > "$MTH/graphify-out/graph.json"
printf 'w\n' > "$MTH/other.txt"
printf 'ren\n' > "$MTH/ren.txt"
git -C "$MTH" add graphify-out/graph.json other.txt ren.txt
TICKET_ID_REQUIRED=0 git -C "$MTH" commit -q -m "chore: seed"
printf '{"v":1}\n' > "$MTH/graphify-out/graph.json"
printf 'x\n' > "$MTH/other.txt"
git -C "$MTH" add other.txt
mt_commit "MT10 generated-by trailer, only graphify-out paths, another file staged: accepted" 0 "$MTH" "chore: publish graph

$MT_GEN" graphify-out/graph.json
printf '{"v":2}\n' > "$MTH/graphify-out/graph.json"
mt_commit "MT10 no trailer: refused" 1 "$MTH" "chore: publish graph" graphify-out/graph.json
printf 'y\n' > "$MTH/other.txt"
mt_commit "MT11 generated-by trailer with a path outside graphify-out: refused" 1 "$MTH" "chore: publish graph

$MT_GEN" graphify-out/graph.json other.txt
mt_commit "MT12 generated-by another script, graphify-out only: refused" 1 "$MTH" "chore: publish graph

Generated-by: scripts/other.sh" graphify-out/graph.json
git -C "$MTH" mv ren.txt graphify-out/ren.txt
mt_commit "MT13 generated-by trailer, a rename from outside graphify-out into it: refused" 1 "$MTH" "chore: publish graph

$MT_GEN" graphify-out/ren.txt ren.txt
rm -rf "$MTH"

if [ "$failures" -eq 0 ]; then
  echo "OK: all cases passed"
  exit 0
fi
echo "FAIL: $failures case(s) failed"
exit 1
