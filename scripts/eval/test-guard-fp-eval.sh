#!/usr/bin/env bash
# Promise: without this suite the weekly eval could send command arguments or secrets to Jira, search the wrong project, or touch a guard.
# shellcheck disable=SC2016
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
EVAL="$HERE/guard-fp-eval.mjs"
CAD="$HERE/guard-fp-cadence.sh"
TMP="$(. "$HERE/../lib/himmel-tmp.sh" && himmel_tmp_mkdir guard-fp-eval-test)" || { echo "test-guard-fp-eval: no scratch dir" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

command -v node >/dev/null 2>&1 || { echo "SKIP test-guard-fp-eval: node not on PATH"; exit 0; }

node "$HERE/fixtures/guard-fp-eval/make-fixture.mjs" "$TMP/dirty"
node "$HERE/fixtures/guard-fp-eval/make-fixture.mjs" "$TMP/clean" clean
node "$HERE/fixtures/guard-fp-eval/make-fixture.mjs" "$TMP/leaks" leaks

STUB="$TMP/stub"; mkdir -p "$STUB" "$TMP/home"
export HOME="$TMP/home"
cat >"$STUB/jira" <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$TMP/jira-calls"
case "\$1" in
  list) [ -f "$TMP/list-out" ] && cat "$TMP/list-out"; exit 0 ;;
  create) for a in "\$@"; do [ "\$prev" = "--desc-file" ] && cp "\$a" "$TMP/created-body"; prev="\$a"; done; echo "TST-99999"; exit 0 ;;
  comment) for a in "\$@"; do [ "\$prev" = "--comment-file" ] && cp "\$a" "$TMP/comment-body"; prev="\$a"; done; exit 0 ;;
esac
exit 2
EOF
chmod +x "$STUB/jira"
export GUARD_FP_JIRA="$STUB/jira"
unset GUARD_FP_EPIC
export JIRA_PROJECT_KEY=TST
NOW="2026-12-08T12:00:00Z"
run() { node "$EVAL" --now "$NOW" --claude-dir "$1/claude" --log "$1/hook-runs.jsonl" "${@:2}"; }

hooks_state() { git -C "$ROOT" status --porcelain -- scripts/hooks .claude/settings.json .claude/settings.local.json 2>/dev/null; }
BEFORE="$(hooks_state)"; export BEFORE

: >"$TMP/jira-calls"; rm -f "$TMP/list-out"
OUT="$(run "$TMP/dirty" --dry-run 2>&1)"; RC=$?
check "dry-run exits 0" '[ "$RC" -eq 0 ]'
check "dry-run flags the seeded guard" 'grep -q "^FLAGGED noisy-guard.sh: refusals 130" <<<"$OUT"'
check "dry-run table marks the seeded guard FLAG and the quiet one keep" 'grep -Eq "^noisy-guard.sh +130 .* FLAG$" <<<"$OUT" && grep -Eq "^quiet-guard.sh +5 .* keep$" <<<"$OUT"'
check "dry-run does not flag the clean guard" '! grep -q "FLAGGED quiet-guard.sh" <<<"$OUT"'
check "dry-run prints the refused command shapes" '[ "$(grep -c "^  shape " <<<"$OUT")" -eq 2 ] && grep -q "shape 1: ls (129 refused)" <<<"$OUT" && grep -q "shape 2: curl (1 refused)" <<<"$OUT"'
check "dry-run says it would file" 'grep -q "DRY would file" <<<"$OUT"'
check "dry-run prints no token and no deny line" '! grep -q "ghp_" <<<"$OUT" && ! grep -q "blocked, token" <<<"$OUT"'
check "dry-run prints no argument or path of a refused command" '! grep -q "/srv/" <<<"$OUT" && ! grep -q "Authorization" <<<"$OUT"'
check "dry-run makes no create or comment call" '! grep -Eq "^(create|comment) " "$TMP/jira-calls"'

: >"$TMP/jira-calls"
OUT="$(run "$TMP/clean" 2>&1)"; RC=$?
check "a clean window exits 0 and files nothing" '[ "$RC" -eq 0 ] && grep -q "no guard flagged" <<<"$OUT" && [ ! -s "$TMP/jira-calls" ]'

: >"$TMP/jira-calls"; rm -f "$TMP/list-out"
OUT="$(run "$TMP/dirty" --epic TST-7 2>&1)"; RC=$?; LIVE_OUT="$OUT"; export LIVE_OUT
check "live run files one ticket under the epic with the label" '[ "$RC" -eq 0 ] && [ "$(grep -c "^create " "$TMP/jira-calls")" -eq 1 ] && grep -q -- "--parent TST-7" "$TMP/jira-calls" && grep -q -- "--labels guard-fp-tuning" "$TMP/jira-calls"'
check "the epic is named in the ticket body" 'grep -q "Part of epic TST-7" "$TMP/created-body"'
check "the open-ticket search is scoped to the project" 'grep -q "^list --jql project = TST AND statusCategory != Done " "$TMP/jira-calls"'
: >"$TMP/jira-calls"
run "$TMP/dirty" >/dev/null 2>&1
check "without an epic the ticket is filed standalone" '! grep -q -- "--parent" "$TMP/jira-calls" && grep -q -- "--labels guard-fp-tuning,standalone" "$TMP/jira-calls"'
: >"$TMP/jira-calls"; rm -f "$TMP/list-out"; run "$TMP/dirty" --epic TST-7 >/dev/null 2>&1
check "live run names the new key" 'grep -q "filed TST-99999" <<<"$LIVE_OUT"'
check "ticket body carries the numbers and the shapes, with no path and no token" 'grep -q "refused 130 calls" "$TMP/created-body" && grep -q "^ls (129 refused)$" "$TMP/created-body" && ! grep -q "/srv/" "$TMP/created-body" && ! grep -q "ghp_" "$TMP/created-body"'
check "ticket body has the seven sections" 'for s in Impact What Why Plan DoD Proof "Agent detail"; do grep -q "^## $s\$" "$TMP/created-body" || exit 1; done'
cat >"$TMP/policy.mjs" <<'EOF'
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
const [policy, file] = process.argv.slice(2);
const { validateTicketBody } = await import(pathToFileURL(policy).href);
for (const labels of [['guard-fp-tuning'], ['guard-fp-tuning', 'standalone']]) {
  const r = validateTicketBody({ format: 'markdown', body: readFileSync(file, 'utf8') }, { issueType: 'Task', labels });
  if (!r.valid) { console.log(JSON.stringify(r.diagnostics)); process.exit(1); }
}
EOF
check "the ticket body is accepted by the ticket policy with the labels the job sets" 'node "$TMP/policy.mjs" "$ROOT/marketplace/plugins/himmel-ops/scripts/ticket-policy.mjs" "$TMP/created-body"'
check "the ticket names the scorecard metric" 'grep -qx "Metric: guard_denials_24h" "$TMP/created-body"'
check "the create call answers the duplicate search with a reason naming the guard" 'grep -q "^create .* --new-reason .*noisy-guard" "$TMP/jira-calls"'

: >"$TMP/jira-calls"; printf 'TST-123\tTask\tTo Do\tnoisy guard tuning\n' >"$TMP/list-out"
OUT="$(run "$TMP/dirty" 2>&1)"; RC=$?
check "an open ticket on the topic gets a comment, not a new ticket" '[ "$RC" -eq 0 ] && grep -q "^comment TST-123 " "$TMP/jira-calls" && ! grep -q "^create " "$TMP/jira-calls" && ! grep -q "ghp_" "$TMP/comment-body"'

OUT="$(node "$EVAL" --now "$NOW" --claude-dir "$TMP/none" --log "$TMP/none/hook-runs.jsonl" 2>&1)"; RC=$?
check "no readable log exits 3 and says so" '[ "$RC" -eq 3 ] && grep -q "nothing evaluated" <<<"$OUT"'

printf '#!/usr/bin/env bash\nexit 1\n' >"$TMP/stub/jira-bad"; chmod +x "$TMP/stub/jira-bad"
OUT="$(GUARD_FP_JIRA="$TMP/stub/jira-bad" run "$TMP/dirty" 2>&1)"; RC=$?
check "a failing Jira search is reported and exits 4 live" '[ "$RC" -eq 4 ] && grep -q "FAIL noisy-guard.sh" <<<"$OUT"'
OUT="$(GUARD_FP_JIRA="$TMP/stub/jira-bad" run "$TMP/dirty" --dry-run 2>&1)"; RC=$?
check "a failing Jira search also exits 4 in dry-run" '[ "$RC" -eq 4 ] && grep -q "FAIL noisy-guard.sh" <<<"$OUT"'

cat >"$STUB/jira-why" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "$WHY_ON" ]; then
  printf 'jira: --new-reason: x\njira: refused: REASON-%s see /srv/made/up.md with ghp_madeupmadeupmadeup0000.\nStart the body with this shape:\n\n## Impact\n<a hint>\n\n' "$1" >&2
  exit 1
fi
[ "$1" = "list" ] && [ "$WHY_ON" = "comment" ] && printf 'TST-123\tTask\tTo Do\tnoisy guard\n'
exit 0
EOF
chmod +x "$STUB/jira-why"
cat >"$STUB/jira-shapes" <<'EOF'
#!/usr/bin/env bash
printf 'jira: refused: REASON-shapes %s\n' "$SHAPE" >&2
exit 1
EOF
chmod +x "$STUB/jira-shapes"
SHAPES_OUT=""
for shape in 'Bearer made-up-bearer' 'password=made-up-pw' 'api_key: made-up-key' '{"access_token": "made-up-at"}' \
    'password="made-up two words"' '"passwd": "made\"up-tail"' "secret='made-up lit-tail\\'" \
    'Cookie: sessionid=made-up-cookie' 'Set-Cookie: id=made-up-cookie' 'session_id=made-up-id' \
    'eyJmYWtl.eyJmYWtl.c2ln' 'AKIAMADEUPMADEUP0000'; do
    SHAPES_OUT="$SHAPES_OUT$(SHAPE="$shape" GUARD_FP_JIRA="$STUB/jira-shapes" run "$TMP/dirty" 2>&1)"$'\n'
done
export SHAPES_OUT
check "short secret shapes are removed from a logged reason too" '[ "$(grep -c "FAIL .*REASON-shapes .*<token>" <<<"$SHAPES_OUT")" -ge 12 ] && ! grep -Eq "made-up|two words|up-tail|lit-tail|eyJmYWtl|AKIAMADE" <<<"$SHAPES_OUT"'
printf '#!/usr/bin/env bash\nkill -TERM "$$"\n' >"$STUB/jira-stopped"
chmod +x "$STUB/jira-stopped"
OUT="$(GUARD_FP_JIRA="$STUB/jira-stopped" run "$TMP/dirty" 2>&1)"; RC=$?
check "a ticket command that stopped without stderr reports its signal" '[ "$RC" = 4 ] && grep -q "SIGTERM" <<<"$OUT"'
WHY_OUT=""
for on in list create comment; do WHY_OUT="$WHY_OUT$(WHY_ON=$on GUARD_FP_JIRA="$STUB/jira-why" run "$TMP/dirty" 2>&1)"$'\n'; done
check "a refused list, create or comment logs the reason without a path or token" 'grep -q "FAIL noisy-guard.sh: .*REASON-list" <<<"$WHY_OUT" && grep -q "FAIL create: .*REASON-create" <<<"$WHY_OUT" && grep -q "FAIL comment on TST-123: .*REASON-comment" <<<"$WHY_OUT" && ! grep -q "/srv/" <<<"$WHY_OUT" && ! grep -q "ghp_" <<<"$WHY_OUT"'

: >"$TMP/jira-calls"; rm -f "$TMP/list-out"
OUT="$(run "$TMP/dirty" --dryrun 2>&1)"; RC=$?
check "an unknown argument exits 1 and calls no Jira" '[ "$RC" -eq 1 ] && grep -q "unknown argument: --dryrun" <<<"$OUT" && [ ! -s "$TMP/jira-calls" ]'

OUT="$(unset JIRA_PROJECT_KEY; run "$TMP/dirty" 2>&1)"; RC=$?
check "a live run without JIRA_PROJECT_KEY exits 2 before any Jira call" '[ "$RC" -eq 2 ] && grep -q "JIRA_PROJECT_KEY is not set" <<<"$OUT" && [ ! -s "$TMP/jira-calls" ]'
OUT="$(unset JIRA_PROJECT_KEY; run "$TMP/dirty" --dry-run 2>&1)"; RC=$?
check "a dry-run without JIRA_PROJECT_KEY still works" '[ "$RC" -eq 0 ] && grep -q "DRY would file" <<<"$OUT"'
: >"$TMP/jira-calls"
OUT="$(run "$TMP/dirty" --epic 2>&1)"; RC=$?; export RC
check "a flag without its value exits 1 and calls no Jira" '[ "$RC" -eq 1 ] && grep -q "missing value" <<<"$OUT" && [ ! -s "$TMP/jira-calls" ]'
LEAK_RE="URLPASSWD1|CURLPASSWD2|PRIVTOK3|APIKEY4|JSONPASS5|MYSQLPW6|SSHPW7|B64LEAK8|PICKSECRET9|FIRSTTOK10|BASENAMESEC11|SUBCMDSEC14|PRIVPKG15"; export LEAK_RE
: >"$TMP/jira-calls"; rm -f "$TMP/list-out" "$TMP/created-body" "$TMP/comment-body"
LEAK_OUT="$(run "$TMP/leaks" --epic TST-7 2>&1)"; export LEAK_OUT
printf 'TST-123\tTask\tTo Do\tleaky guard tuning\n' >"$TMP/list-out"
LEAK_OUT2="$(run "$TMP/leaks" 2>&1)"; export LEAK_OUT2
check "leak shapes (URL creds, curl -u, header tokens, JSON password, mysql -p, sshpass -p, base64 with a slash) never reach the ticket body" '[ -s "$TMP/created-body" ] && ! grep -Eq "$LEAK_RE" "$TMP/created-body"'
check "leak shapes never reach the comment body" '[ -s "$TMP/comment-body" ] && ! grep -Eq "$LEAK_RE" "$TMP/comment-body"'
check "leak shapes never reach the console output" '! grep -Eq "$LEAK_RE" <<<"$LEAK_OUT$LEAK_OUT2"'
check "the bodies still carry the command shapes" 'grep -q "^curl (" "$TMP/created-body" && grep -q "^git log (" "$TMP/created-body" && grep -q "^(other) (" "$TMP/created-body" && grep -q "^npx (" "$TMP/comment-body"'
SHAPES="$(node -e 'import("'"$EVAL"'").then((m) => console.log([m.shape("git status -s"), m.shape("git SUBCMDSEC14 x"), m.shape("/opt/BASENAMESEC11/git log"), m.shape("FIRSTTOK10 go"), m.shape("npx PRIVPKG15"), m.shape("A=b ls"), m.shape("cd /x && tail -n 5 f")].join("|")))')"; export SHAPES
check "shape keeps only a known tool name and a known verb" '[ "$SHAPES" = "git status|git|git log|(other)|npx|(env-assignment)|tail" ]'

check "the eval and the cadence have no path to hook files or settings" '! grep -Eq "scripts/hooks|settings(\.local)?\.json|run-hook-with|hooks\.json" "$EVAL" "$CAD"'
check "the eval opens files for writing only for its scratch body" '[ "$(grep -c "writeFileSync" "$EVAL")" -eq 3 ] && ! grep -Eq "appendFile|createWriteStream|copyFile|renameSync|chmodSync|symlinkSync" "$EVAL"'
check "the runs left hooks and settings untouched" '[ "$(hooks_state)" = "$BEFORE" ]'

export GUARDFP_CRONTAB="$STUB/crontab" GUARDFP_RUNNER_DIR="$TMP/runner"
CR="$TMP/cron"; mkdir -p "$CR"
cat >"$STUB/crontab" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-l" ]; then [ -f "$CR/tab" ] && { cat "$CR/tab"; exit 0; }; echo "no crontab for test" >&2; exit 1; fi
cat >"$CR/tab"
EOF
chmod +x "$STUB/crontab"
check "cadence arm --dry-run writes nothing" 'bash "$CAD" arm --dry-run | grep -q "^DRY guard-fp-cadence: would write" && [ ! -e "$TMP/runner" ]'
JIRA_PROJECT_KEY=TST CLAUDE_CONFIG_DIR="$TMP/cfg" bash "$CAD" arm --epic TST-7 >"$TMP/arm.out" 2>&1; ARC=$?
check "cadence arm installs a weekly Monday entry and a runner (or refuses under the test guard)" '{ [ "$ARC" -eq 0 ] && grep -Eq "^00 08 \* \* 1 .* # HIMMEL-GuardFpEval\$" "$CR/tab" && grep -q "JIRA_PROJECT_KEY=TST" "$TMP/runner/guard-fp-cadence.sh" && grep -q "GUARD_FP_EPIC=TST-7" "$TMP/runner/guard-fp-cadence.sh" && grep -q " run --repo " "$TMP/runner/guard-fp-cadence.sh"; } || { [ "$ARC" -eq 77 ] && [ ! -e "$CR/tab" ]; }'
if [ "$ARC" -eq 0 ]; then
  check "cadence runner keeps a custom CLAUDE_CONFIG_DIR" 'grep -q "CLAUDE_CONFIG_DIR=" "$TMP/runner/guard-fp-cadence.sh"'
  check "cadence status reports ARMED" 'bash "$CAD" status | grep -q "^ARMED .*HIMMEL-GuardFpEval"'
  check "cadence re-arm without --force refuses" '! bash "$CAD" arm >/dev/null 2>&1'
  bash "$CAD" disarm >/dev/null 2>&1
  check "cadence disarm removes the entry and the runner" '! grep -q "HIMMEL-GuardFpEval" "$CR/tab" && [ ! -e "$TMP/runner/guard-fp-cadence.sh" ]'
fi
printf '00 08 * * 1 /x/guard-fp-cadence.sh # HIMMEL-GuardFpEval\n' >"$CR/tab"
check "cadence status reports ARMED for live row" 'bash "$CAD" status | grep -q "^ARMED .*HIMMEL-GuardFpEval"'
printf '  # 00 08 * * 1 /x/guard-fp-cadence.sh # HIMMEL-GuardFpEval\n' >"$CR/tab"
check "cadence status reports not armed for commented-out row" 'bash "$CAD" status | grep -q "^not armed .*HIMMEL-GuardFpEval"'
rm -f "$CR/tab"

export CADENCE_ALERT_FILE="$TMP/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$TMP/alert-sent" CADENCE_ALERT_SEND_CMD="$STUB/notify"
printf '#!/usr/bin/env bash\nexit 0\n' >"$STUB/notify"; chmod +x "$STUB/notify"
: >"$TMP/jira-calls"; rm -f "$TMP/list-out"
CADOUT="$(GUARDFP_EVAL_MJS="$TMP/eval-stub.mjs" bash "$CAD" run --repo "$ROOT" 2>&1)"; CRC=$?; export CADOUT CRC
check "cadence run with a failing eval exits non-zero and raises the alert" '[ "$CRC" -ne 0 ] && grep -q "guard-fp-eval" "$TMP/alerts.log"'
ALERTS_BEFORE="$(wc -l <"$TMP/alerts.log")"; export ALERTS_BEFORE
GUARDFP_EVAL_MJS="$TMP/eval-stub.mjs" bash "$CAD" run --repo "$ROOT" --dry-run >/dev/null 2>&1
check "cadence run --dry-run raises and clears no alert" '[ "$(wc -l <"$TMP/alerts.log")" -eq "$ALERTS_BEFORE" ]'

printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >>"%s"\n' "$TMP/sent" >"$STUB/notify"
printf 'console.log("  FAIL create: REASON-alert"); process.exit(4);\n' >"$TMP/eval-why.mjs"
CADOUT="$(GUARDFP_EVAL_MJS="$TMP/eval-why.mjs" bash "$CAD" run --repo "$ROOT" 2>&1)"; CRC=$?
check "cadence run puts the refusal reason into the alert and keeps it in the log" '[ "$CRC" -eq 4 ] && grep -q "REASON-alert" "$TMP/sent" && grep -q "FAIL create: REASON-alert" <<<"$CADOUT"'
printf 'console.log("  FAIL comment: REASON-second"); process.exit(4);\n' >"$TMP/eval-why.mjs"
GUARDFP_EVAL_MJS="$TMP/eval-why.mjs" bash "$CAD" run --repo "$ROOT" >/dev/null 2>&1; CRC=$?
check "cadence sends a second alert when the refusal changes at the same exit code" '[ "$CRC" -eq 4 ] && [ "$(wc -l <"$TMP/sent")" -eq 2 ] && tail -n 1 "$TMP/sent" | grep -q "comment: REASON-second"'

echo "guard-fp-eval: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
