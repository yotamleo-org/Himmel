#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # A && B || C is intentional in check(), as in test-relay-bind.sh; backticks are literal brief text
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PF="$HERE/launch-preflight.sh"
command -v jq >/dev/null 2>&1 || { echo "skip - test-launch-preflight.sh: needs jq"; exit 0; }
command -v node >/dev/null 2>&1 || { echo "skip - test-launch-preflight.sh: needs node"; exit 0; }

# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
T="$(tmpdir)" || { echo "FAIL: tmpdir failed" >&2; exit 1; }
T="$(cd "$T" && pwd)"
trap 'rm -rf "$T"' EXIT
export HOME="$T/home"
export HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$HOME"
fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
has() { case "$3" in *"$2"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$3] lacks [$2]"; fails=$((fails+1)) ;; esac; }

git init -q --bare "$T/origin.git"
git init -q "$T/repo"
git -C "$T/repo" remote add origin "$T/origin.git"
mkdir -p "$T/repo/scripts/lib"
echo x > "$T/repo/scripts/lib/present.sh"
git -C "$T/repo" add -A
git -C "$T/repo" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m base
git -C "$T/repo" push -q origin HEAD:main
SHA="$(git -C "$T/repo" rev-parse --short HEAD)"

cat > "$T/lint.sh" <<'STUB'
#!/usr/bin/env bash
[ -z "${LINT_ENV_LOG:-}" ] || printf '%s\n' "${JIRA_PROJECTS-unset}" > "$LINT_ENV_LOG"
case "${LINT_MODE:-pass}" in
    pass) echo "brief-lint: guard-lib ok root=x" >&2; exit 0 ;;
    mute) exit 0 ;;
    corebypass) printf '%s\n' "brief-lint: guard-lib bypass=hook-integrity scripts/lib/x.sh" "brief-lint: b.md: core gate: ABC-1 NO-SPEC" >&2; exit 3 ;;
    coreskip) printf '%s\n' "brief-lint: b.md: core gate: ABC-1 NO-SPEC" "brief-lint: guard-lib skipped=no-writes-path why" >&2; exit 3 ;;
    guard) [ "${HIMMEL_HOOK_INTEGRITY_BYPASS_OK:-}" = 1 ] && exit 0
           echo "brief-lint: b.md: launch with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 only if the ticket edits these files: scripts/lib/redact.sh" >&2; exit 3 ;;
    core) echo "brief-lint: b.md: core gate: ABC-1 NO-SPEC" >&2; exit 3 ;;
esac
STUB
cat > "$T/gh.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
case "${GH_MODE:-merged}" in
    merged) echo '[{"number":7,"title":"feat(x): [ABC-2] done","body":"Ticket coverage\ncompletes-ticket: yes"}]' ;;
    partial) echo '[{"number":7,"title":"feat(x): [ABC-2] part","body":"completes-ticket: no\nRemaining: more"}]' ;;
    yesterday) echo '[{"number":7,"title":"feat(x): [ABC-2] x","body":"completes-ticket: yesterday\n> completes-ticket: yes"}]' ;;
    substring) echo '[{"number":7,"title":"feat(x): [ABC-22] other","body":"completes-ticket: yes"}]' ;;
    mislabel) echo '[{"number":7,"title":"feat(x): [ABC-2] part","body":"completes-ticket: yes\nRemaining: the second half"}]' ;;
    deferredstays) echo '[{"number":7,"title":"feat(x): [ABC-2] part","body":"completes-ticket: yes\n\n## Ticket coverage\n- the second half deferred -> ABC-2"}]' ;;
    handedoff) echo '[{"number":7,"title":"feat(x): [ABC-2] part","body":"completes-ticket: yes\n\n## Ticket coverage\n- the second half deferred -> ABC-9"}]' ;;
    twoprs) echo '[{"number":7,"title":"feat(x): [ABC-2] part","body":"completes-ticket: yes\nRemaining: more"},{"number":8,"title":"feat(x): [ABC-2] rest","body":"completes-ticket: yes"}]' ;;
    none) echo '[]' ;;
    fail) exit 1 ;;
esac
STUB
cat > "$T/jira-cli.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$JIRA_LOG"
case "${JIRA_MODE:-open}" in
    done) echo '{"fields":{"status":{"name":"Done","statusCategory":{"key":"done"}}}}' ;;
    open) echo '{"fields":{"status":{"name":"In Progress","statusCategory":{"key":"indeterminate"}}}}' ;;
    junk) echo 'not json' ;;
    fail) exit 1 ;;
esac
STUB
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/jira-never.sh"
cat > "$T/jira-done.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = ABC-2 ]
STUB
chmod +x "$T/gh.sh" "$T/jira-done.sh" "$T/jira-cli.sh" "$T/jira-never.sh"
unset LAUNCH_PREFLIGHT_JIRA_DONE LAUNCH_PREFLIGHT_REMAINDER JIRA_MODE GH_MODE
export GH_LOG="$T/gh.log" JIRA_LOG="$T/jira.log"
must() { "$@" || { echo "FAIL - setup: $*"; fails=$((fails+1)); }; }
export LAUNCH_PREFLIGHT_LINT="$T/lint.sh" LAUNCH_PREFLIGHT_GH="$T/gh.sh" LAUNCH_PREFLIGHT_JIRA_CLI="$T/jira-cli.sh" LAUNCH_PREFLIGHT_NO_FETCH=1
mkdir -p "$T/router/scripts/himmelctl"
must cp -R "$HERE/../lanes" "$HERE/../lib" "$HERE/../hooks" "$HERE/../guardrails" "$HERE/../models" "$HERE/../ci" "$T/router/scripts/"
must cp -R "$HERE/../himmelctl/lib" "$T/router/scripts/himmelctl/"
export LAUNCH_PREFLIGHT_ROUTE="$T/router/scripts/lanes/route.mjs"

brief() {
    local f="$T/$1.md"; shift
    { printf 'ROUTE: build\n\n# ABC-1 a ticket\n\n'; printf '%s\n' "$@"; } > "$f"
    grep -q '^> \*\*Writes:' "$f" || printf '> **Writes:** scripts/t3/x.sh\n' >> "$f"
    echo "$f"
}
run() { out="$("$@" 2>&1)"; rc=$?; }

b="$(brief clean '> **Writes:** scripts/t3/x.sh')"
run bash "$PF" check "$b" --repo "$T/repo"
check "clean brief passes" "$rc" 0
has "clean brief says OK" "PREFLIGHT OK" "$out"

unset JIRA_PROJECTS
LINT_ENV_LOG="$T/lint-env" run bash "$PF" check "$b" --repo "$T/repo"
check "a brief with a ticket heading scopes the lint to its project" "$(cat "$T/lint-env")" ABC
printf 'ROUTE: build\n\n# no ticket here\n' > "$T/nokey.md"
LINT_ENV_LOG="$T/lint-env" run bash "$PF" check "$T/nokey.md" --repo "$T/repo"
check "a brief with no ticket heading leaves JIRA_PROJECTS unset" "$(cat "$T/lint-env")" unset

LINT_MODE=guard run bash "$PF" check "$b" --repo "$T/repo"
check "guard-lib refuses" "$rc" 1
has "guard-lib named" "PREFLIGHT GUARD-LIB" "$out"
LINT_MODE=guard run bash "$PF" check "$b" --repo "$T/repo" --profile maintainer-hooks
check "guard-lib passes on maintainer-hooks" "$rc" 0

LINT_MODE=core run bash "$PF" check "$b" --repo "$T/repo"
check "no-spec refuses" "$rc" 1
has "no-spec named" "PREFLIGHT CORE-SPEC" "$out"
has "no-spec reason carried" "NO-SPEC" "$out"

LINT_MODE=corebypass run bash "$PF" check "$b" --repo "$T/repo" --profile maintainer-hooks
has "a core refusal behind a guard-lib bypass line names the core reason" "PREFLIGHT CORE-SPEC brief-lint: b.md: core gate" "$out"
LINT_MODE=coreskip run bash "$PF" check "$b" --repo "$T/repo"
has "a core refusal still says the guard check was skipped" "PREFLIGHT WARN GUARD-LIB skipped=no-writes-path why" "$out"
has "and names the core reason" "PREFLIGHT CORE-SPEC brief-lint: b.md: core gate" "$out"
LINT_MODE=mute run bash "$PF" check "$b" --repo "$T/repo"
check "a lint that says nothing about guard files does not block" "$rc" 0
has "a lint that says nothing about guard files is reported as a skip" "PREFLIGHT WARN GUARD-LIB skipped=no-answer" "$out"

raw() { local f="$T/$1.md"; shift; printf '%s\n' "$@" > "$f"; echo "$f"; }
real() { LAUNCH_PREFLIGHT_LINT="$HERE/../handover/chief-kit/brief-lint.sh" run bash "$PF" check "$@" --repo "$T/repo"; }
lacks() { case "$3" in *"$2"*) echo "FAIL - $1: [$3] has [$2]"; fails=$((fails+1)) ;; *) echo "ok - $1" ;; esac; }
mkdir -p "$T/noyaml"
printf '#!/usr/bin/env bash\ncase "$3" in *"import yaml"*) echo "brief-lint: bypass=no-pyyaml x" >&2; exit 0 ;; esac\nexec "%s" "$@"\n' "$(command -v python3)" > "$T/noyaml/python3"
chmod +x "$T/noyaml/python3"
b="$(raw gl_guard 'ROUTE: build' '# a guard edit' '> **Writes:** scripts/lib/bash-ast.sh')"
real "$b"
check "a build brief naming a guard file with no resume_cwd is refused" "$rc" 1
has "and the refusal names the file" "PREFLIGHT GUARD-LIB brief-lint: $b: launch with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1" "$out"
has "and the guard that runs it" "scripts/lib/bash-ast.sh (run by " "$out"
real "$b" --profile maintainer-hooks
check "the same brief passes on maintainer-hooks" "$rc" 0
has "and says OK" "PREFLIGHT OK" "$out"
b="$(raw gl_gone '---' "resume_cwd: $T/not-made-yet" '---' '# a guard edit' '> **Writes:** scripts/lib/bash-ast.sh')"
real "$b" --kind build
check "a resume_cwd that does not exist does not skip the guard check" "$rc" 1
has "and it is a guard refusal" "PREFLIGHT GUARD-LIB" "$out"
b="$(raw gl_desc '---' 'description: Edit a guard' '---' 'ROUTE: build' '# a guard edit' '> **Writes:** scripts/lib/bash-ast.sh')"
PATH="$T/noyaml:$PATH" real "$b"
has "a notice printed before the refusal does not hide its reason" "PREFLIGHT GUARD-LIB brief-lint: $b: launch with" "$out"
has "and that notice really is printed first" "brief-lint: bypass=no-pyyaml" "$(PATH="$T/noyaml:$PATH" bash "$HERE/../handover/chief-kit/brief-lint.sh" --core-only --skip-bucket --guard-root "$HERE/../.." "$b" 2>&1 | sed -n 1p)"
b="$(raw gl_comma 'ROUTE: build' '# a guard edit' '> **Writes:** docs/x.md, scripts/lib/bash-ast.sh')"
real "$b"
has "a comma-separated Writes line is read too" "PREFLIGHT GUARD-LIB" "$out"
b="$(raw gl_control 'ROUTE: build' '# no guard file' '> **Writes:** scripts/cr/review-round.sh')"
real "$b"
check "a brief that touches no guard file passes" "$rc" 0
check "and prints nothing but OK" "$out" "PREFLIGHT OK"

no_writes() {
    local label="$1" f="$2"; shift 2
    real "$f" "$@"
    check "$label is refused" "$rc" 1
    has "$label: the refusal says what to add" 'PREFLIGHT WRITES the build brief has no filled Writes line: add `> **Writes:** <path> <path>`' "$out"
}
no_writes "a build brief with no Writes line" "$(raw w_none 'ROUTE: build' '# a build')"
no_writes "a --kind build brief with no Writes line" "$(raw w_kind '# a build')" --kind build
no_writes "a build brief with an empty Writes line" "$(raw w_empty 'ROUTE: build' '# a build' '> **Writes:** ' '> scripts/lib/bash-ast.sh')"
no_writes "a build brief with the template placeholder" "$(raw w_tpl 'ROUTE: build' '# a build' '> **Writes:** <exact files>')"
no_writes "a build brief whose Writes line is not bold" "$(raw w_plain 'ROUTE: build' '# a build' '> Writes: scripts/lib/bash-ast.sh')"
no_writes "a build brief whose only Writes line is a fenced example" "$(raw w_fence 'ROUTE: build' '# a build' '```' '> **Writes:** docs/x.md' '```')"
no_writes "a Writes example behind a backtick fence inside a tilde fence" "$(raw w_nest 'ROUTE: build' '# a build' '~~~' '```' '> **Writes:** docs/x.md' '```' '~~~')"
no_writes "a build brief whose ROUTE line follows a fence closed with two spaces before it" "$(raw w_indent '```' 'an example' '  ```' 'ROUTE: build' '# a build')"
no_writes "a Writes example after a fence line that has an info string" "$(raw w_info 'ROUTE: build' '# a build' '~~~' '~~~yaml' '> **Writes:** docs/x.md' '~~~')"
real "$(raw w_quoted '# a survey' '```' 'ROUTE: build' '```')" --kind research
check "a ROUTE line in a fenced example does not make the brief a build" "$rc" 0
b="$(raw w_research 'ROUTE: research' '# not a build')"
real "$b"
check "a brief that is no build needs no Writes line" "$rc" 0
has "and says the guard check was skipped" "PREFLIGHT WARN GUARD-LIB skipped=no-writes-line" "$out"
b="$(raw w_nonenamed 'ROUTE: build' '# a build' '> **Writes:** none named')"
real "$b"
check "a build brief that names no write passes" "$rc" 0
has "and says why nothing was checked" "PREFLIGHT WARN GUARD-LIB skipped=no-writes-path" "$out"

b="$(brief reqok "> **Requires:** \`scripts/lib/present.sh\` $SHA")"
run bash "$PF" check "$b" --repo "$T/repo"
check "present prerequisites pass" "$rc" 0
b="$(brief reqpath '> **Requires:** scripts/lib/missing.sh')"
run bash "$PF" check "$b" --repo "$T/repo"
check "missing path refuses" "$rc" 1
has "missing path named" "PREREQ path scripts/lib/missing.sh" "$out"
b="$(brief reqsha '> **Requires:** deadbeefdeadbeef')"
run bash "$PF" check "$b" --repo "$T/repo"
check "unknown commit refuses" "$rc" 1
has "unknown commit named" "PREREQ commit deadbeefdeadbeef" "$out"
b="$(brief dep '> **Depends on:** ABC-2')"
GH_MODE=none run bash "$PF" check "$b" --repo "$T/repo"
check "unmerged dependency refuses" "$rc" 1
has "unmerged dependency named" "Depends on ABC-2 has no merged PR" "$out"
GH_MODE=merged run bash "$PF" check "$b" --repo "$T/repo"
check "completing merged dependency passes" "$rc" 0
has "the dependency search asks for merged PRs" "--state merged" "$(cat "$GH_LOG")"
has "the dependency search is limited to main" "--base main" "$(cat "$GH_LOG")"
GH_MODE=partial run bash "$PF" check "$b" --repo "$T/repo"
check "partial merge does not satisfy a dependency" "$rc" 1
GH_MODE=yesterday run bash "$PF" check "$b" --repo "$T/repo"
check "a marker that is not a bare yes does not satisfy a dependency" "$rc" 1
GH_MODE=substring run bash "$PF" check "$b" --repo "$T/repo"
check "a key that is a substring of another key does not match" "$rc" 1
GH_MODE=partial LAUNCH_PREFLIGHT_JIRA_DONE="$T/jira-done.sh" run bash "$PF" check "$b" --repo "$T/repo"
check "a Done Jira ticket satisfies a dependency" "$rc" 0
GH_MODE=mislabel run bash "$PF" check "$b" --repo "$T/repo"
check "a merge marked complete that still carries a Remaining line is refused" "$rc" 1
has "the mislabelled merge is named" "PREREQ Depends on ABC-2" "$out"
GH_MODE=deferredstays run bash "$PF" check "$b" --repo "$T/repo"
check "a deferred line that stays on the ticket is refused" "$rc" 1
GH_MODE=handedoff run bash "$PF" check "$b" --repo "$T/repo"
check "a hand-off to another ticket is a remainder and is refused" "$rc" 1
GH_MODE=twoprs run bash "$PF" check "$b" --repo "$T/repo"
check "a later clean merge satisfies a dependency past an earlier mislabelled one" "$rc" 0
GH_MODE=mislabel LAUNCH_PREFLIGHT_JIRA_DONE="$T/jira-done.sh" run bash "$PF" check "$b" --repo "$T/repo"
check "a Done Jira ticket still satisfies a dependency whose merge carries a remainder" "$rc" 0

: > "$JIRA_LOG"
JIRA_MODE="done" GH_MODE=none run bash "$PF" check "$b" --repo "$T/repo"
check "with no override a Done Jira ticket satisfies a dependency" "$rc" 0
has "the default provider reads the ticket as JSON" "get ABC-2 --json" "$(cat "$JIRA_LOG")"
JIRA_MODE=open GH_MODE=none run bash "$PF" check "$b" --repo "$T/repo"
check "with no override an open Jira ticket does not satisfy a dependency" "$rc" 1
JIRA_MODE=open GH_MODE=merged run bash "$PF" check "$b" --repo "$T/repo"
check "an open Jira ticket still passes through a clean merged PR" "$rc" 0
JIRA_MODE=fail GH_MODE=none run bash "$PF" check "$b" --repo "$T/repo"
check "a failing Jira CLI counts as not Done" "$rc" 1
JIRA_MODE=junk GH_MODE=none run bash "$PF" check "$b" --repo "$T/repo"
check "an unreadable Jira answer counts as not Done" "$rc" 1
LAUNCH_PREFLIGHT_JIRA_CLI="$T/absent-jira.sh" GH_MODE=none run bash "$PF" check "$b" --repo "$T/repo"
check "an absent Jira CLI counts as not Done" "$rc" 1
LAUNCH_PREFLIGHT_JIRA_CLI="$T/absent-jira.sh" GH_MODE=merged run bash "$PF" check "$b" --repo "$T/repo"
check "an absent Jira CLI leaves the merged PR path working" "$rc" 0
: > "$JIRA_LOG"
JIRA_MODE="done" GH_MODE=none LAUNCH_PREFLIGHT_JIRA_DONE="$T/jira-never.sh" run bash "$PF" check "$b" --repo "$T/repo"
check "an explicit provider replaces the default" "$rc" 1
check "an explicit provider leaves the default unread" "$(wc -c < "$JIRA_LOG" | tr -d ' ')" 0
printf 'process.stdout.write(JSON.stringify({fields:{status:{statusCategory:{key:"done"}}}}));\n' > "$T/jira-cli.js"
LAUNCH_PREFLIGHT_JIRA_CLI="$T/jira-cli.js" GH_MODE=none run bash "$PF" check "$b" --repo "$T/repo"
check "a .js Jira CLI runs under node" "$rc" 0
printf 'raise SystemExit(3)\n' > "$T/remainder-broken.py"
LAUNCH_PREFLIGHT_REMAINDER="$T/remainder-broken.py" GH_MODE=merged run bash "$PF" check "$b" --repo "$T/repo"
check "a remainder parser that fails does not let a merged PR pass" "$rc" 1

unset LAUNCH_PREFLIGHT_NO_FETCH
run bash "$PF" check "$b" --repo "$T/repo"
check "fetching origin main passes" "$rc" 0
check "a successful fetch leaves its stamp" "$([ -f "$T/repo/.git/launch-preflight.fetched" ] && echo yes)" yes
rm -f "$T/repo/.git/launch-preflight.fetched"
must git -C "$T/repo" remote set-url origin "$T/absent.git"
run bash "$PF" check "$b" --repo "$T/repo"
has "a failed fetch warns" "could not fetch origin main" "$out"
check "a failed fetch leaves no stamp" "$([ -f "$T/repo/.git/launch-preflight.fetched" ] && echo yes || echo no)" no
must git -C "$T/repo" remote set-url origin "$T/origin.git"
must git -C "$T/repo" worktree add -q -b wt "$T/wt" >/dev/null 2>&1
run bash "$PF" check "$b" --repo "$T/wt"
check "a linked worktree fetches" "$rc" 0
check "the stamp lives in the common git dir" "$([ -f "$T/repo/.git/launch-preflight.fetched" ] && echo yes)" yes
check "no stamp lands in the worktree git dir" "$([ -e "$T/repo/.git/worktrees/wt/launch-preflight.fetched" ] && echo yes || echo no)" no
must git -C "$T/repo" remote set-url origin "$T/absent.git"
run bash "$PF" check "$b" --repo "$T/repo"
case "$out" in *"could not fetch"*) echo "FAIL - the main checkout reuses the worktree's fresh stamp"; fails=$((fails+1)) ;; *) echo "ok - the main checkout reuses the worktree's fresh stamp" ;; esac
must git -C "$T/repo" remote set-url origin "$T/origin.git"
export LAUNCH_PREFLIGHT_NO_FETCH=1
GH_MODE=fail run bash "$PF" check "$b" --repo "$T/repo"
check "unreadable gh warns, does not refuse" "$rc" 0
has "unreadable gh warned" "WARN PREREQ" "$out"

b="$(brief route '> **Writes:** scripts/t3/x.sh')"
run bash "$PF" check "$b" --repo "$T/repo" --model sonnet --effort medium
check "matching route passes" "$rc" 0
run bash "$PF" check "$b" --repo "$T/repo" --model opus --effort low
check "mismatched route refuses" "$rc" 1
has "route named" "PREFLIGHT ROUTE build" "$out"
b="$(brief noroute)"
sed -i.bak '1d' "$b" && rm -f "$b.bak"
run bash "$PF" check "$b" --repo "$T/repo" --model sonnet --effort medium
check "route without kind refuses" "$rc" 1
run bash "$PF" check "$b" --repo "$T/repo" --model sonnet --effort medium --kind build
check "route with --kind passes" "$rc" 0
b="$(brief noroutereason '> **Reason:** the brief needs the deeper model for this diff')"
sed -i.bak '1d' "$b" && rm -f "$b.bak"
run bash "$PF" check "$b" --repo "$T/repo" --model sonnet --effort medium
check "a reason covers a missing ROUTE line" "$rc" 0
b="$(brief reasoned '> **Reason:** the brief needs the deeper model for this diff')"
run bash "$PF" check "$b" --repo "$T/repo" --model opus --effort low
check "an off-route brief with a Reason line passes" "$rc" 0
has "it warns DEVIATION" "PREFLIGHT WARN DEVIATION build" "$out"
has "and still says OK" "PREFLIGHT OK" "$out"

b="$(brief align '> **Writes:** scripts/hooks/guard-x.sh')"
run bash "$PF" check "$b" --repo "$T/repo" --model opus --effort low
has "a misaligned route prints the table's configured route" "table route" "$out"
case "$out" in *REFUSAL-PRONE*) echo "FAIL - no refusal-prone routing remains"; fails=$((fails+1)) ;; *) echo "ok - no refusal-prone routing remains" ;; esac
run bash "$PF" check "$b" --repo "$T/repo" --model gpt-6.2-sol
case "$out" in *REFUSAL-PRONE*) echo "FAIL - gpt-6.2-sol on a guard brief is not warned about"; fails=$((fails+1)) ;; *) echo "ok - gpt-6.2-sol on a guard brief is not warned about" ;; esac

cat > "$T/route-stub.mjs" <<'STUB'
const a = process.argv.slice(2);
const has = (f) => a.includes(f);
const val = (f) => a[a.indexOf(f) + 1];
const say = (rc, body) => { process.stdout.write(typeof body === 'string' ? body : `${JSON.stringify(body)}\n`); process.exit(rc); };
if (a[0] !== 'verify') process.exit(64);
if (!has('--role')) {
  if (has('--model') && has('--brief') && has('--kind')) say(0, { ok: true, route: {} });
  process.exit(64);
}
if (['--instance', '--model', '--effort'].some(has) || val('--role') !== 't3' || !has('--brief') || !has('--kind')) process.exit(64);
const opus = { lane: 'opus', model: 'claude-opus-5-5', bank: 'open' };
switch (process.env.BANK_STUB || 'reroute') {
  case 'reroute': say(0, { ok: true, route: opus });
  case 'unknown': say(0, { ok: true, route: { ...opus, bank: 'unknown' } });
  case 'spent': say(0, { ok: true, route: { ...opus, bank: 'spent' } });
  case 'refusal': say(1, { ok: false, route: { refusal: 'no row' } });
  case 'codex': say(0, { ok: true, route: { lane: 'codex-t3', model: 'gpt-6.2-sol', bank: 'open' } });
  case 'junk': say(0, 'not json\n');
  case 'rc1': say(1, { ok: false, route: opus, differences: [{ field: 'kind' }] });
  case 'okfalse': say(0, { ok: false, route: opus });
  case 'nomodel': say(0, { ok: true, route: { lane: 'opus', bank: 'open' } });
  case 'agy_gemini': say(0, { ok: true, route: { lane: 'antigravity-t3', model: 'gemini-4-carbon', bank: 'open' } });
  case 'agy_third_party': say(0, { ok: true, route: { lane: 'antigravity-t3', model: 'claude-opus-5-5', bank: 'open' } });
  case 'agy_unknown': say(0, { ok: true, route: { lane: 'antigravity-t3', model: 'gemini-3.5-pro', bank: 'open' } });
  default: process.exit(64);
}
STUB
bank_cache() {
    printf '{"capturedAt":"%s","limits":[{"usedPercent":%s,"windowDurationMins":10080,"resetsAt":"2099-01-01T00:00:00Z"}]}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" > "$T/bank.json"
}
bank_lines() { printf '%s\n' "$out" | grep -c 'BANK'; }
USAGE_LOG="$T/usage.log"; export USAGE_LOG
cat > "$T/usage-stub.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "${CADENCE_USAGE_LANE-unset}" "${CADENCE_USAGE_MODEL-unset}" "${CADENCE_USAGE_WORKER-unset}" >> "$USAGE_LOG"
echo "bank-preflight: noise" >&2
[ "${USAGE_STUB:-}" = empty ] || echo "${USAGE_STUB:-PROCEED}"
exit "${USAGE_STUB_RC:-0}"
STUB
LAUNCH_PREFLIGHT_USAGE_PREFLIGHT="$T/usage-stub.sh"; export LAUNCH_PREFLIGHT_USAGE_PREFLIGHT
bb="$(brief bankbrief '> **Writes:** scripts/t3/x.sh')"
bank_run() {
    CODEX_USAGE_CACHE="$T/bank.json" LAUNCH_PREFLIGHT_ROUTE="$T/route-stub.mjs" run bash "$PF" check "$bb" --repo "$T/repo" "$@"
}
CODEX_FLAGS=(--model gpt-6.2-sol --effort high --instance codex_x)
unset LANE_FUNDED_MAX_PCT CLAUDEX_USAGE_REFUSE_PCT CODEX_USAGE_PROBE_CMD CODEX_USAGE_CACHE_TTL_SECONDS BANK_STUB LAUNCH_PREFLIGHT_BANK_VALUE

bank_cache 40
bank_run "${CODEX_FLAGS[@]}"
check "an open bank leaves a Codex launch passing" "$rc" 0
has "an open bank prints only OK" "PREFLIGHT OK" "$out"
check "an open bank prints no BANK line" "$(bank_lines)" 0
case "$out" in *"PREFLIGHT ROUTE"*) echo "FAIL - an open bank run has no ROUTE line"; fails=$((fails+1)) ;; *) echo "ok - an open bank run has no ROUTE line" ;; esac

bank_cache 100
BANK_STUB=reroute bank_run "${CODEX_FLAGS[@]}"
check "a low bank with a launchable other lane refuses" "$rc" 1
has "a low bank reroutes to the table's lane and model" "PREFLIGHT BANK reroute lane=opus model=claude-opus-5-5" "$out"
has "the reroute line carries used_percent and threshold" "used_percent=100 threshold=100" "$out"
check "a reroute prints one BANK line" "$(bank_lines)" 1
case "$out" in *"PREFLIGHT ROUTE"*) echo "FAIL - the exit 1 comes from the bank stage"; fails=$((fails+1)) ;; *) echo "ok - the exit 1 comes from the bank stage" ;; esac
case "$out" in *"BANK defer"*) echo "FAIL - a reroute is not a defer"; fails=$((fails+1)) ;; *) echo "ok - a reroute is not a defer" ;; esac
BANK_STUB=unknown bank_run --instance codex_x --model gpt-6.2-sol --effort high
has "a route whose bank is unknown is still a reroute target" "PREFLIGHT BANK reroute lane=opus" "$out"

for mode in spent refusal codex junk rc1 okfalse nomodel; do
    BANK_STUB=$mode bank_run "${CODEX_FLAGS[@]}"
    check "a low bank defers on $mode" "$rc" 1
    has "defer on $mode names the reset" "PREFLIGHT BANK defer until=2099-01-01T00:00:00.000Z used_percent=100 threshold=100" "$out"
    check "defer on $mode prints one BANK line" "$(bank_lines)" 1
    case "$out" in *"PREFLIGHT ROUTE"*|*"BANK reroute"*) echo "FAIL - defer on $mode only defers"; fails=$((fails+1)) ;; *) echo "ok - defer on $mode only defers" ;; esac
done

bank_cache 100
bank_run "${CODEX_FLAGS[@]}"
check "a bank exactly at the threshold is low" "$rc" 1
has "the boundary refusal is a BANK line" "PREFLIGHT BANK" "$out"
bank_cache 99
bank_run "${CODEX_FLAGS[@]}"
check "a bank just under the threshold is open" "$rc" 0

bank_cache 99
LANE_FUNDED_MAX_PCT=99 bank_run "${CODEX_FLAGS[@]}"
check "LANE_FUNDED_MAX_PCT lowers the threshold" "$rc" 1
bank_cache 100

bank_run --instance codex_x
check "the brief ROUTE line gives the kind when --kind is absent" "$rc" 1
has "the brief ROUTE line is enough to ask the table" "PREFLIGHT BANK reroute lane=opus" "$out"
sed '1d' "$bb" > "$T/nokind.md"
CODEX_USAGE_CACHE="$T/bank.json" LAUNCH_PREFLIGHT_ROUTE="$T/route-stub.mjs" run bash "$PF" check "$T/nokind.md" --repo "$T/repo" --instance codex_x
check "a brief with no ROUTE line and no --kind defers" "$rc" 1
has "no ROUTE line reads as a defer" "PREFLIGHT BANK defer" "$out"
bank_run --instance codex_x --kind build
has "--kind alone is enough to ask the table" "PREFLIGHT BANK reroute lane=opus" "$out"

bank_run --instance claudeAgent_x --model sonnet --effort high
check "a low bank does not touch a Claude launch" "$rc" 0
check "a Claude launch prints no BANK line" "$(bank_lines)" 0
USAGE_STUB=SKIPPED-BANK LAUNCH_PREFLIGHT_BANK_VALUE="$T/no-such-reader.mjs" bank_run --instance claudeAgent_x --model sonnet --effort high
check "a spent Claude budget refuses when the Codex lane reader fails" "$rc" 1
has "and names the Claude budget" "PREFLIGHT BANK defer lane=native" "$out"
bank_run --model sonnet --effort high
check "a launch with no instance is not a Codex launch" "$rc" 0
check "a launch with no instance prints no BANK line" "$(bank_lines)" 0

rm -f "$T/bank.json"
bank_run "${CODEX_FLAGS[@]}"
check "a missing cache does not block" "$rc" 0
has "a missing cache warns" "PREFLIGHT WARN BANK unknown reason=\"codex bank cache missing" "$out"
check "a missing cache prints one BANK line" "$(bank_lines)" 1
has "an unknown bank still passes" "PREFLIGHT OK" "$out"
echo '{not json' > "$T/bank.json"
bank_run "${CODEX_FLAGS[@]}"
check "an unparseable cache refuses (fail closed)" "$rc" 1
has "an unparseable cache is a BANK unreadable refusal naming the repair" "PREFLIGHT BANK unreadable file=$T/bank.json reason=\"codex bank cache unparseable" "$out"
has "the refusal names the repair" "delete it so the next probe rewrites it" "$out"
has "the refusal names the cache file (unparseable)" "file=$T/bank.json" "$out"
echo '{}' > "$T/bank.json"
bank_run "${CODEX_FLAGS[@]}"
check "a cache with no limits array refuses" "$rc" 1
has "the refusal names the cache file (no limits array)" "file=$T/bank.json" "$out"
printf '{"limits":[{"usedPercent":95,"windowDurationMins":10080,"resetsAt":"2099-01-01T00:00:00Z"}]}\n' > "$T/bank.json"
bank_run "${CODEX_FLAGS[@]}"
check "a cache with no capturedAt refuses" "$rc" 1
has "the refusal names the cache file (no capturedAt)" "file=$T/bank.json" "$out"
printf '{"capturedAt":"yesterday","limits":[{"usedPercent":95,"windowDurationMins":10080,"resetsAt":"2099-01-01T00:00:00Z"}]}\n' > "$T/bank.json"
bank_run "${CODEX_FLAGS[@]}"
check "a cache whose capturedAt is not a date refuses" "$rc" 1
has "the refusal names the cache file (capturedAt not a date)" "file=$T/bank.json" "$out"
: > "$T/bank.json"
bank_run "${CODEX_FLAGS[@]}"
check "an empty cache file refuses" "$rc" 1
has "the refusal names the cache file (empty)" "file=$T/bank.json" "$out"
mkdir -p "$T/home/.himmel/cache"
echo '{not json' > "$T/home/.himmel/cache/codex-bank.json"
run env -u CODEX_USAGE_CACHE HOME="$T/home" LAUNCH_PREFLIGHT_ROUTE="$T/route-stub.mjs" bash "$PF" check "$bb" --repo "$T/repo" "${CODEX_FLAGS[@]}"
check "a broken cache at the default path refuses" "$rc" 1
has "the refusal names the default cache path" "file=$T/home/.himmel/cache/codex-bank.json" "$out"
bank_cache 10
chmod 000 "$T/bank.json"
bank_run "${CODEX_FLAGS[@]}"
chmod 600 "$T/bank.json"
if [ "$(id -u)" = 0 ]; then echo "skip - chmod 000 cache (running as root)"; else
check "an unreadable (chmod 000) cache refuses (fail closed)" "$rc" 1
has "an unreadable cache is a BANK unreadable refusal" "PREFLIGHT BANK unreadable file=$T/bank.json reason=\"codex bank cache unreadable" "$out"
has "the refusal names the cache file (chmod 000)" "file=$T/bank.json" "$out"
fi
bank_cache 10
bank_run "${CODEX_FLAGS[@]}"
check "a valid low-use cache still passes (negative control)" "$rc" 0
printf '{"capturedAt":"2020-01-01T00:00:00Z","limits":[{"usedPercent":95,"windowDurationMins":10080,"resetsAt":"2099-01-01T00:00:00Z"}]}\n' > "$T/bank.json"
bank_run "${CODEX_FLAGS[@]}"
check "a stale cache does not block" "$rc" 0
has "a stale cache warns with its reason" "PREFLIGHT WARN BANK unknown reason=\"codex bank cache stale" "$out"
printf '{"capturedAt":"%s","limits":[{"usedPercent":95,"windowDurationMins":300,"resetsAt":"2099-01-01T00:00:00Z"}]}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$T/bank.json"
bank_run "${CODEX_FLAGS[@]}"
check "a cache with no weekly window does not block" "$rc" 0
has "a cache with no weekly window warns" "PREFLIGHT WARN BANK unknown reason=\"codex bank cache holds no live weekly window" "$out"

printf '#!/usr/bin/env node\nprocess.exit(1);\n' > "$T/bank-broken.mjs"
bank_cache 95
LAUNCH_PREFLIGHT_BANK_VALUE="$T/bank-broken.mjs" bank_run "${CODEX_FLAGS[@]}"
check "a failing bank reader does not block" "$rc" 0
has "a failing bank reader warns" "PREFLIGHT WARN BANK unknown reason=\"codex bank reader failed\"" "$out"

cat > "$T/bank-nothreshold.mjs" <<'STUB'
const a = process.argv.slice(2);
if (a[0] === '--lane-of') process.stdout.write('codex-t3\n');
else if (a[0] === '--threshold') process.exit(1);
else process.stdout.write('{"bank":"codex","window":"weekly","state":"measured","used_percent":95,"resets_at":"2099-01-01T00:00:00.000Z"}\n');
STUB
LAUNCH_PREFLIGHT_BANK_VALUE="$T/bank-nothreshold.mjs" bank_run "${CODEX_FLAGS[@]}"
check "an unreadable threshold does not block" "$rc" 0
has "an unreadable threshold warns" "PREFLIGHT WARN BANK unknown reason=\"codex bank threshold unreadable\"" "$out"
check "an unreadable threshold prints one BANK line" "$(bank_lines)" 1

agy_run() {
    : > "$T/usage.log"
    USAGE_LOG="$T/usage.log" LAUNCH_PREFLIGHT_USAGE_PREFLIGHT="$T/usage-stub.sh" LAUNCH_PREFLIGHT_ROUTE="$T/route-stub.mjs" run bash "$PF" check "$bb" --repo "$T/repo" "$@"
}
AGY_FLAGS=(--model gemini-3.5-pro --effort high --instance antigravity_x)
bank_cache 40
USAGE_STUB=SKIPPED-BANK BANK_STUB=spent agy_run "${AGY_FLAGS[@]}"
check "a spent Antigravity pool refuses" "$rc" 1
has "a spent Antigravity pool defers" "PREFLIGHT BANK defer lane=antigravity-t3 model=gemini-3.5-pro" "$out"
check "an Antigravity defer prints one BANK line" "$(bank_lines)" 1
check "the usage stub got the lane, model and ticket" "$(cat "$T/usage.log")" "antigravity-t3|gemini-3.5-pro|ABC-1"
USAGE_STUB=SKIPPED-BANK BANK_STUB=reroute agy_run "${AGY_FLAGS[@]}"
check "a spent pool with a launchable other lane refuses" "$rc" 1
has "a spent pool reroutes to the table's lane" "PREFLIGHT BANK reroute lane=opus model=claude-opus-5-5" "$out"
USAGE_STUB=SKIPPED-BANK BANK_STUB=reroute agy_run --model gemini-3.5-pro --effort high --instance antigravity_design_x
check "a spent design pool refuses" "$rc" 1
has "a design instance asks for the design lane" "PREFLIGHT BANK" "$out"
check "the usage stub got the design lane" "$(cat "$T/usage.log")" "antigravity-t3-design|gemini-3.5-pro|ABC-1"
USAGE_STUB=SKIPPED-BANK USAGE_STUB_RC=1 BANK_STUB=spent agy_run "${AGY_FLAGS[@]}"
check "SKIPPED-BANK with a nonzero usage-preflight exit still refuses" "$rc" 1
has "nonzero SKIPPED-BANK defers" "PREFLIGHT BANK defer lane=antigravity-t3 model=gemini-3.5-pro" "$out"
USAGE_STUB=PROCEED USAGE_STUB_RC=1 agy_run "${AGY_FLAGS[@]}"
check "PROCEED with a nonzero exit warns instead of silently admitting" "$rc" 0
has "nonzero PROCEED warns" "PREFLIGHT WARN BANK unknown reason=\"antigravity quota verdict PROCEED with exit 1\"" "$out"
USAGE_STUB=SKIPPED-BANK BANK_STUB=agy_gemini agy_run --model gemini-4-neon --effort high --instance antigravity_design_x
check "a spent Gemini pool does not reroute to another lane on the same Gemini pool" "$rc" 1
has "same-pool candidate defers" "PREFLIGHT BANK defer lane=antigravity-t3-design model=gemini-4-neon" "$out"
USAGE_STUB=SKIPPED-BANK BANK_STUB=agy_unknown agy_run --model gemini-3.5-pro --effort high --instance antigravity_design_x
check "an unknown Antigravity pool does not reroute to another Antigravity lane" "$rc" 1
has "unknown-pool candidate defers" "PREFLIGHT BANK defer lane=antigravity-t3-design model=gemini-3.5-pro" "$out"
USAGE_STUB=SKIPPED-BANK BANK_STUB=agy_third_party agy_run --model gemini-4-neon --effort high --instance antigravity_x
check "a spent Gemini pool can reroute to the separate third-party pool" "$rc" 1
has "different-pool candidate reroutes" "PREFLIGHT BANK reroute lane=antigravity-t3 model=claude-opus-5-5" "$out"
USAGE_STUB=PROCEED agy_run "${AGY_FLAGS[@]}"
check "an open Antigravity pool passes" "$rc" 0
check "an open Antigravity pool prints no BANK line" "$(bank_lines)" 0
USAGE_STUB=BANK-UNKNOWN agy_run "${AGY_FLAGS[@]}"
check "an unknown verdict does not block" "$rc" 0
has "an unknown verdict warns" "PREFLIGHT WARN BANK unknown reason=\"antigravity quota verdict BANK-UNKNOWN\"" "$out"
USAGE_STUB=empty agy_run "${AGY_FLAGS[@]}"
check "an empty verdict does not block" "$rc" 0
has "an empty verdict warns" "antigravity quota verdict empty" "$out"
USAGE_STUB=SKIPPED-BANK agy_run --instance antigravity_x
check "an Antigravity launch with no model is not checked" "$rc" 0
check "no model never calls usage-preflight" "$(cat "$T/usage.log")" ""
USAGE_STUB=SKIPPED-BANK agy_run --model sonnet --effort high --instance claudeAgent_x
check "a spent Claude bank refuses" "$rc" 1
has "a spent Claude bank defers" "PREFLIGHT BANK defer lane=native model=sonnet" "$out"
check "the usage stub got the native lane, model and ticket" "$(cat "$T/usage.log")" "native|sonnet|ABC-1"
USAGE_STUB=PROCEED agy_run --model sonnet --effort high --instance claudeAgent_x
check "an open Claude bank passes" "$rc" 0
USAGE_STUB=BANK-UNKNOWN agy_run --model sonnet --effort high --instance claudeAgent_x
check "an unknown Claude bank does not block" "$rc" 0
has "an unknown Claude bank warns" "claude bank verdict BANK-UNKNOWN" "$out"
USAGE_STUB=SKIPPED-FLEET agy_run --model sonnet --effort high --instance claudeAgent_x
check "a process fleet verdict does not block a T3 launch" "$rc" 0
USAGE_STUB=SKIPPED-BANK agy_run --model sonnet --effort high
check "a launch with no instance never reads the Claude bank" "$(cat "$T/usage.log")" ""

run bash "$PF" check "$T/absent.md"
check "unreadable brief is a usage error" "$rc" 2
run bash "$PF" bogus
check "unknown verb is a usage error" "$rc" 2

cat > "$T/threads.json" <<'JSON'
[
 {"threadId":"dead","title":"safety refusal","status":"completed","itemCount":4,"commitCount":0,"pullRequests":[],"ticket":"ABC-9","runId":"run:dead:1","triggerSource":"launch"},
 {"threadId":"nudged","title":"answered a nudge","status":"completed","itemCount":3,"commitCount":0,"pullRequests":[],"triggerSource":"chief-nudge"},
 {"threadId":"built","title":"real work","status":"completed","itemCount":4,"commitCount":2,"pullRequests":[]},
 {"threadId":"pr","title":"opened pr","status":"completed","itemCount":3,"commitCount":0,"pullRequests":[7]},
 {"threadId":"long","title":"long run","status":"completed","itemCount":40,"commitCount":0,"pullRequests":[]},
 {"threadId":"live","title":"still running","status":"running","itemCount":2,"commitCount":0,"pullRequests":[]}
]
JSON
run bash "$PF" early-exit "$T/threads.json"
check "early-exit flags" "$rc" 1
check "early-exit names only the dead thread" "$out" "EARLY-EXIT dead items=4 safety refusal"
run bash "$PF" early-exit --rows "$T/threads.json"
check "early-exit --rows prints the chief-wait failure row" "$out" "$(printf 'ABC-9\tdead\trun:dead:1\tearly_exit\t4\t-')"
cat > "$T/prose.json" <<'JSON'
[
 {"threadId":"ok1","runId":"run:ok1:1","ticket":"ABC-1","status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]},
 {"threadId":"prose id here","runId":"run:x:1","status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]},
 {"threadId":"t3","runId":"run:t3:1","ticket":"see the notes","status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]},
 {"threadId":"t4","status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]},
 {"status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]}
]
JSON
run bash "$PF" early-exit --rows "$T/prose.json"
check "rows with prose or missing ids exit 2" "$rc" 2
has "the valid row is still printed" "$(printf 'ABC-1\tok1\trun:ok1:1\tearly_exit\t2\t-')" "$out"
has "the bad records are counted" "4 flagged record(s)" "$out"
case "$out" in *prose*|*notes*) echo "FAIL - prose reached the rows output"; fails=$((fails+1)) ;; *) echo "ok - prose never reaches the rows output" ;; esac
printf '%s\n' '[{"threadId":"ok\nrm","runId":"run:ml:1","status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]},' \
    ' {"threadId":"ml2","runId":"run:ml2:1","ticket":"ABC-1\nprose","status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]}]' > "$T/multiline.json"
run bash "$PF" early-exit --rows "$T/multiline.json"
check "multi-line ids and tickets are rejected" "$rc" 2
has "multi-line records are counted as bad" "2 flagged record(s)" "$out"
echo '[{"threadId":"nt","runId":"run:nt:1","status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]}]' > "$T/noticket.json"
run bash "$PF" early-exit --rows "$T/noticket.json"
check "a record with valid ids and no ticket prints a dash" "$out" "$(printf -- '-\tnt\trun:nt:1\tearly_exit\t2\t-')"
run bash -c "bash '$PF' early-exit < '$T/threads.json'"
check "early-exit reads stdin" "$rc" 1
echo '[{"threadId":"ok","status":"completed","itemCount":9,"commitCount":0}]' > "$T/clean.json"
run bash "$PF" early-exit "$T/clean.json"
check "early-exit passes a clean list" "$rc" 0
echo '[null]' > "$T/rows.json"
run bash "$PF" early-exit "$T/rows.json"
check "early-exit rejects rows that are not thread objects" "$rc" 2
echo '{}' > "$T/bad.json"
run bash "$PF" early-exit "$T/bad.json"
check "early-exit rejects a non-array" "$rc" 2

mkdir -p "$T/spare/bin"
jq 'del(.rows[].pending.when_spare?)' "$HERE/../lanes/routing-table.json" > "$T/spare/table.json"
echo 'bank-preflight: fable_spare=yes left=40.0 reset_in=72h window=fable account=aaaaaaaaaaaaaaaa window_binding=fable' > "$T/spare/reading"
cat > "$T/spare/bin/bun" <<'STUB'
#!/usr/bin/env bash
for m in haiku sonnet opus fable; do echo "$m funded measured weekly used=1% free=99%"; done
STUB
chmod +x "$T/spare/bin/bun"
printf 'ROUTE: design\n\n# ABC-1 a ticket\n' > "$T/spare/brief.md"
PATH="$T/spare/bin:$PATH" HIMMEL_ROUTE_TABLE="$T/spare/table.json" ROUTE_SPARE_READING_FILE="$T/spare/reading" \
    HIMMEL_ROUTE_LEDGER="$T/spare/ledger.jsonl" HIMMEL_PROVIDER_HEALTH="$T/spare/health.json" HIMMEL_CLAUDE_LANE='' \
    run bash "$PF" check "$T/spare/brief.md" --repo "$T/repo" --model fable --effort high
check "a spare-Fable brief passes the route check" "$rc" 0
check "the route check writes no ledger row" "$([ -s "$T/spare/ledger.jsonl" ] && echo rows || echo none)" none

[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
