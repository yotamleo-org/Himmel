#!/usr/bin/env bash
# evidence: a change to a core script with no signed plan is listed as work, gets its brief, starts its worker, opens its pull request and passes the ready check, nothing asks Jira for a signature, and neither the doctor, the station pulse nor the Status page reports a design as unsigned; a worker may write that its design is done without a signature check, and a ticket that carries the old label for a needed plan is no longer core; a left-over signer mark changes nothing in the guards, and only a decision in force for the ticket opens a maintainer session; design work goes only to workers that T3 may start, and the signer is a retired name that an update takes out of T3; the Telegram bridge has no chat for copies of signed plans; a finished ticket, a worker in the main folder and a title without a ticket key are still refused
# verify: fix
# mutate: scripts/telegram/routes.ts::export const ROUTE_GROUPS = [
# mutate-with: export const ROUTE_GROUPS = ["needs-you", "errors", "go-grants", "sign-in", "spec-copy"] as const;
# tools: bun
# not-shown: GitHub, Jira, the model router and the worktree step, which stubs answer; a live T3 start of a maintainer session
set -Euo pipefail
trap 'echo "fixture error at $LINENO"; exit 2' ERR
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE HIMMEL_JIRA_MIRROR HIMMEL_HOLD_DOC HIMMEL_HOLD_KEY BRIEF_LINT_MIRROR
repo=$PWD
KP=HIMMEL
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
fail() { tail -8 "$w/out"; echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

mkdir -p "$w/home" "$w/mirror" "$w/jira" "$w/worker" "$w/main"
printf '# a ticket\n' > "$w/mirror/$KP-1.md"
cat > "$w/jira/index.js" <<'JS'
const [area, verb, ...rest] = process.argv.slice(2);
require('fs').appendFileSync(process.env.ASKED, `${area} ${verb}\n`);
const key = rest[rest.length - 1];
if (area === 'live-test') { process.stdout.write(require('fs').readFileSync(process.env.LT_FILE, 'utf8')); return; }
if (verb === 'core-check') console.log(`CORE ${key} scripts/handover/chief-kit/go.sh`);
else if (verb === 'spec-check') { console.log(`NO-SPEC ${key}`); process.exitCode = 1; }
else if (verb === 'bucket-check') console.log(key.endsWith('-2') ? `DONE ${key}` : `IN ${key} current=v1 via=mirror`);
else process.exitCode = 2;
JS
git init -q "$w/main"
brief() {
    printf -- '---\ndescription: "Change a core script"\nresume_cwd: %s\n---\n# %s - change a core script\n\n> **Prior art:** none found (a search)\n> **Contract:** change it\n> **Writes:** scripts/handover/chief-kit/go.sh\n\n## Results (newest at the bottom)\n' "$2" "$1" > "$w/brief.md"
}
lint() {
    : > "$w/asked"
    rc=0
    ASKED="$w/asked" HOME="$w/home" HIMMEL_CONFIG_DIR="$w/no-config" JIRA_PROJECTS="$KP" JIRA_PROJECT_KEY="$KP" \
        BRIEF_LINT_MIRROR="$w/mirror" BRIEF_LINT_JIRA_CLI="$w/jira/index.js" \
        bash scripts/handover/chief-kit/brief-lint.sh "$@" "$w/brief.md" > "$w/out" 2>&1 || rc=$?
}
brief "$KP-1" "$w/worker"
lint
[ "$rc" = 0 ] || fail "a worker for a core script with no signed plan is refused"
grep -qx "release bucket-check" "$w/asked" || fail "the start of a worker no longer asks Jira for the ticket's state"
if grep -Eq "^release (core|spec|sign)" "$w/asked"; then fail "the start of a worker asks Jira for a signature"; fi
lint --core-only --skip-bucket
[ "$rc" = 0 ] || fail "the launch check refuses a core script with no signed plan"
echo "worker for a core script, no signed plan: starts"
brief "$KP-2" "$w/worker"
lint
[ "$rc" = 3 ] || fail "a brief for a finished ticket is not refused"
brief "$KP-1" "$w/main"
lint
[ "$rc" = 3 ] || fail "a worker in the main folder is not refused"
brief "$KP-9" "$w/worker"
lint --core-only --skip-bucket
[ "$rc" = 3 ] || fail "the launch check lets a ticket through that Jira does not hold"
echo "finished ticket, unknown ticket, worker in the main folder: refused"

rc=0
# shellcheck disable=SC2016
KP="$KP" bash -c '
    KP=$KP; set -uo pipefail
    . scripts/handover/chief-kit/tests/testlib-ready-check.sh >/dev/null || exit 3
    reset_stubs
    STUB_FILES="scripts/handover/chief-kit/go.sh"
    c=0; out=$(STUB_CORE_ANSWERS="$KP-100|CORE $KP-100 scripts/handover/chief-kit/go.sh" run) || c=$?
    printf "core %s\n" "$c"; grep -F "] 23. " <<< "$out"
    reset_stubs
    STUB_PR_TITLE="chore: no ticket named"
    c=0; out=$(run) || c=$?
    printf "keyless %s\n" "$c"; grep -F "] 23. " <<< "$out"
' "$repo/scripts/handover/chief-kit/evidence-14751.sh" > "$w/out" 2>&1 || rc=$?
[ "$rc" = 0 ] || fail "the ready check could not be run (exit $rc)"
cat "$w/out"
grep -Eq '^\[PASS\] 23\. .*-100$' <<< "$(grep -A1 '^core ' "$w/out")" || fail "the ready check refuses a core script with no signed plan"
grep -Eq '^\[FAIL\] 23\. .*no ticket key in the title' "$w/out" || fail "a title without a ticket key is not refused"
grep -q '^keyless 1$' "$w/out" || fail "the ready check lets a title without a ticket key through"

B=ACME
kit='scripts/handover/chief-kit'
core=scripts/handover/chief-kit/ready-check.sh
mkdir -p "$w/bucket" "$w/handovers" "$w/state" "$w/repo/.claude/worktrees"
: > "$w/state/status-events.jsonl"
printf '#!/bin/sh\nexit 0\n' > "$w/route.sh"
printf '#!/bin/sh\nexit 1\n' > "$w/forge-down.sh"
# shellcheck disable=SC2016
printf '#!/bin/sh\nmkdir -p "$PWD/.claude/worktrees/$(printf %%s "$1" | tr / +)"\n' > "$w/wt.sh"
chmod +x "$w/route.sh" "$w/forge-down.sh" "$w/wt.sh"
cat > "$w/workers.json" <<JSON
[{"label":"N1","completes":"yes","keys":["$B-1"],"slug":"core-fix","branch":"fix/acme-1-core-fix","title":"a core fix","desc":"fix the core thing","why":"it is broken","prior":"none found (searched core thing)","writes":"$core","scope":"$core","scope_short":"$core","commit":"fix(x): [$B-1] fix the core thing"}]
JSON
bash "$kit/fleet-manifest.sh" control init "$w/bucket/fleet.json" --target 4 > /dev/null
: > "$w/asked"
rc=0
ASKED="$w/asked" HOME="$w/home" HIMMEL_CONFIG_DIR="$w/no-config" LT_FILE="$repo/scripts/jira/src/fixtures/live-test-none.json" \
    GEN_BRIEFS_JIRA_CLI="$w/jira/index.js" GEN_BRIEFS_MIRROR="$w/mirror" GEN_BRIEFS_ROUTE_CMD="$w/route.sh" \
    GEN_BRIEFS_GH_CMD="$w/forge-down.sh" GEN_BRIEFS_WORKTREE_CMD="$w/wt.sh" GEN_BRIEFS_NO_WT_CHECK=1 \
    TICKET_STATUS_STATE_DIR="$w/state" BRIEF_LINT_JIRA_CLI="$w/jira/index.js" BRIEF_LINT_MIRROR="$w/mirror" \
    python3 "$kit/gen-briefs.py" "$w/workers.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief BZ \
    --bucket "$w/bucket" --date 2027-01-01 --repo "$w/repo" --handover-root "$w/handovers" \
    --manifest "$w/bucket/fleet.json" > "$w/out" 2>&1 || rc=$?
written=$(find "$w/bucket" -name "$B-1-*.md")
if [ "$rc" != 0 ] || [ -z "$written" ]; then fail "no brief is written for a core script with no signed plan"; fi
if grep -Eq 'core-check|spec-check' "$w/asked"; then fail "the brief writer asks Jira for a signature"; fi
echo "brief for a core script, no signed plan: written"

mkdir -p "$w/list/$B" "$w/git" "$w/fleet"
printf 'v1.0.1\tfalse\t\n' > "$w/list/$B.versions.tsv"
printf -- '---\nkey: "%s"\ntype: "Task"\nstatus: "To Do"\nstatusCategory: "x"\npriority: "Medium"\nlabels: []\nfixVersions: ["v1.0.1"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# %s: a core script\n\n## Description\n\nWrites: %s\n\nDoD\n- the row is green\n\nProof\n- a row that fails before the change\n' \
    "$B-31" "$B-31" "$core" > "$w/list/$B/$B-31.md"
git init -q -b main "$w/git"
git -C "$w/git" -c user.name=t -c user.email=t -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m init
printf '{"schema":1,"workers":[]}\n' > "$w/fleet/fleet.json"
# shellcheck disable=SC2016
printf '#!/bin/sh\ncase "$1 $2" in "pr list") exit 0 ;; esac\nexit 1\n' > "$w/gh-none"
chmod +x "$w/gh-none"
: > "$w/asked"
rc=0
ASKED="$w/asked" HOME="$w/home" HANDOVER_DIR="$w/handovers" USER_SLUG=tester TICKET_STATUS_STATE_DIR="$w/state" \
    HIMMEL_ADMISSIONS_LEDGER="$w/no-ledger" NEXT_DISPATCH_BODY_CACHE=off NEXT_DISPATCH_NOW=1796000000 \
    NEXT_DISPATCH_GIT_DIR="$w/git" NEXT_DISPATCH_MAIN_REF='main' NEXT_DISPATCH_MIRROR="$w/list/$B" \
    NEXT_DISPATCH_GH_CMD="$w/gh-none" NEXT_DISPATCH_JIRA_CLI="$w/jira/index.js" \
    bash "$kit/next-dispatchable.sh" --no-classify --workers-from "$w/fleet/fleet.json" --top 5 > "$w/out" 2> "$w/err" || rc=$?
[ "$rc" = 0 ] || fail "the work list ended with exit $rc"
grep -q "^LOCAL[^[:space:]]*[[:space:]]$B-31[[:space:]]" "$w/out" || fail "the work list does not offer a core script with no signed plan as work"
if grep -Eq 'core-check|spec-check' "$w/asked"; then fail "the work list asks Jira for a signature"; fi
echo "core script on the work list, no signed plan: offered"

mkdir -p "$w/design" "$w/claude" "$w/pulse"
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN keys=%s\n' "$B-41" > "$w/design/$B-41-N1-design.md"
printf '#!/bin/sh\necho "NO-SPEC %s"\nexit 1\n' "$B-41" > "$w/unsigned"
printf '#!/bin/sh\nexit 0\n' > "$w/noop"
chmod +x "$w/unsigned" "$w/noop"
doctor() {
    HOME="$w/home" CLAUDE_DIR="$w/claude" HIMMEL_CONFIG_DIR="$w/no-config" HIMMEL_BUCKET_DIR="$w/design" HIMMEL_JIRA_MIRROR="$w/mirror" \
        HIMMEL_DOCTOR_SPEC_CHECK_PROBE="$w/unsigned" \
        bash scripts/himmel-doctor.sh --root "$repo" --only "$1" --json --no-color > "$w/out" 2>&1 || true
}
doctor C121
grep -q '"id":"C121-' "$w/out" || fail "the doctor gives no answer"
for id in C119 C120; do
    doctor "$id"
    grep -q "takes known check ids" "$w/out" || fail "the doctor still has the check $id for a design nobody signed"
done
echo "doctor, a design nobody signed: no check looks for it"
HOME="$w/home" PULSE_STATE_DIR="$w/pulse" PULSE_CRONTAB="$w/noop" PULSE_SYSTEMCTL="$w/noop" PULSE_UNIT_DIR="$w/pulse" \
    bash scripts/observability/station-state-pulse.sh status > "$w/out" 2>&1 || fail "the station pulse does not list its steps"
grep -q 'ticket_drift: ' "$w/out" || fail "the station pulse does not list its steps"
if grep -q 'unsigned' "$w/out"; then fail "the station pulse still looks for unsigned designs"; fi
echo "station pulse: no step looks for unsigned designs"

mkdir -p "$w/owed/specs/designs"
printf 'SPEC CLEAN\n' > "$w/owed/specs/designs/$B-31-core.md.critic-spec-r1.md"
printf '## Open operator items\n- approve the held spend\n' > "$w/owed/x-HANDOFF.md"
bun scripts/telegram/chief-route.ts round-seed --all "$w/owed/specs" > "$w/out" 2>&1 || fail "the design rounds could not be recorded"
cat > "$w/owed.mjs" <<'JS'
const { readOwed } = await import(process.argv[2]);
const o = readOwed(process.env);
console.log(o.state, JSON.stringify(o.items ?? o.reason));
JS
HOME="$w/home" HIMMEL_CONFIG_DIR="$w/no-config" HIMMEL_JIRA_MIRROR="$w/list/$B" HIMMEL_BUCKET_DIR="$w/owed" JIRA_PROJECT_KEY="$B" \
    bun "$w/owed.mjs" "$repo/scripts/config-ui/board.ts" > "$w/out" 2>&1 || fail "the page cannot read what waits"
grep -q 'approve the held spend' "$w/out" || fail "the page does not show an open question"
if grep -q "$B-31" "$w/out"; then fail "the page says that a design waits for a signature"; fi
echo "page, a design nobody signed: nothing waits"

cat > "$w/label.ts" <<'TS'
const { coreMatch } = await import(`${process.argv[2]}/scripts/jira/src/release/core.ts`);
const snap = (key, label) => [key, { key, type: "Task", priority: "Medium", status: "To Do", labels: [label] }];
console.log(coreMatch([], ["A-1", "A-2"], { patterns: [], issues: new Map([snap("A-1", "spec-required"), snap("A-2", "core")]) }).join(", "));
TS
bun "$w/label.ts" "$repo" > "$w/out" 2>&1 || fail "the core question cannot be asked"
grep -qx 'NOT-CORE A-1, CORE A-2 label core' "$w/out" || fail "a ticket is core because it once needed a signed plan"
echo "old label for a needed plan: no longer core"
printf '# worker\n\nYour RETASK token is X-1.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' > "$w/$B-7-N7-design-2027-01-01.md"
mkdir -p "$w/vault/.git"
cp templates/luna-second-brain/.gitleaks.toml "$w/vault/.gitleaks.toml"
rc=0
HOME="$w/home" TICK_VAULT_DIR="$w/vault" APPEND_RESULTS_BUS="$w/noop" OWE_JIRA_CLI="$w/noop" WORKER_SESSION_JIRA_STATUS=0 \
    bash "$kit/append-results.sh" "$w/$B-7-N7-design-2027-01-01.md" "LIVE — READY-TO-SIGN keys=$B-7" > "$w/out" 2>&1 || rc=$?
[ "$rc" = 0 ] || fail "a worker may not write that its design is done (exit $rc)"
echo "design done, no signature check: written"
rc=0
jq -nc '{tool_name: "Bash", tool_input: {command: "git commit -m x"}}' | HIMMEL_SIGNER=1 bash scripts/hooks/guard-rm-writes.sh > "$w/out" 2>&1 || rc=$?
[ "$rc" = 0 ] || fail "the guard still holds a session to the signer's rules"
rc=0
HIMMEL_SIGNER=1 bash -c '. scripts/lib/go-gate.sh && chief_worker' > "$w/out" 2>&1 || rc=$?
[ "$rc" = 1 ] || fail "a signer mark still makes a session a worker"
echo "left-over signer mark: no rule follows from it"
cat > "$w/profiles.mjs" <<'JS'
import { readFileSync } from 'node:fs';
const { profiles } = JSON.parse(readFileSync(`${process.argv[2]}/scripts/lanes/plugin-profiles.json`, 'utf8'));
const entry = (i) => { const p = profiles[i.replace('claudeAgent_', '')]; return !!p && p.t3Entry !== false; };
const kinds = JSON.parse(readFileSync(`${process.argv[2]}/scripts/lanes/routing-table.json`, 'utf8')).claude_instances;
for (const [kind, instances] of Object.entries(kinds)) for (const i of instances) {
    if (!entry(i)) console.log(`${kind}: no entry for ${i}`);
}
console.log(`design: ${kinds.design}`);
console.log(`signer: ${entry('claudeAgent_signer') ? 'an entry' : 'retired'}`);
JS
HOME="$w/home" HIMMEL_CONFIG_DIR="$w/no-config" bun "$w/profiles.mjs" "$repo" > "$w/out" 2>&1 || fail "the worker profiles cannot be read"
grep -q '^signer: retired' "$w/out" || fail "T3 may still start a signer"
if grep -q ': no entry for ' "$w/out"; then fail "work is routed to a worker that T3 may not start"; fi
grep -qx 'design: claudeAgent_worker-impl' "$w/out" || fail "design work no longer goes to a worker"
echo "design work: goes to a worker, the signer is retired"
records="$w/records/specs/decisions"
mkdir -p "$records" "$w/records/release/v1"
echo '{}' > "$w/records/release/v1/release.json"
jq -nc '("abcd" * 16) as $h | {kind: "spec", id: "O-v1-0001", ts: "2026-12-24T01:00:00Z", mac: "m", prev: "", decision: "1", keys: ["ACME-1"], spec_path: "/s.md", spec_sha256: $h, plan_path: null, supersedes: null}' > "$w/records/release/v1/operator.jsonl"
printf '%s\n' '{"id":1,"date":"2026-12-24","line":"edit the hook","path":"d.md","status":"in-force","tickets":["ACME-1"]}' > "$records/rulings-in-force.jsonl"
opens() {
    rc=0
    bash -c '. scripts/lib/go-gate.sh && . scripts/hooks/t3-maintainer-lib.sh && t3m_signed_work "$@"' x "$w/records" "$1" "$2" > "$w/out" 2>&1 || rc=$?
}
opens "decision 1" ACME-1
[ "$rc" = 0 ] || fail "a decision in force for the ticket does not open a maintainer session (exit $rc)"
opens "decision 1" ACME-2
[ "$rc" != 0 ] || fail "a decision for another ticket opens a maintainer session"
opens "O-v1-0001" ACME-1
[ "$rc" != 0 ] || fail "a signed plan still opens a maintainer session"
echo "maintainer session: a decision in force opens it, a signed plan does not"
mkdir -p "$w/tg"
printf '{"allowFrom":["7"],"groups":{}}\n' > "$w/tg/access.json"
printf '{"telegram":{"chats":{"errors":{"id":-1001},"spec-copy":{"id":-1002}}}}\n' > "$w/tg/config.json"
HOME="$w/home" HIMMEL_CONFIG_DIR="$w/tg" TELEGRAM_ACCESS_PATH="$w/tg/access.json" bun scripts/telegram/routes.ts show > "$w/out" 2>&1 || fail "the bridge does not list its chats"
grep -q '^errors chat=-1001 state=ok' "$w/out" || fail "the bridge lost the chat for errors"
if grep -q -- '-1002\|^spec-copy' "$w/out"; then fail "the bridge still has a chat for copies of signed plans"; fi
echo "Telegram: no chat for copies of signed plans"

export HOME="$w/home" JIRA_PROJECT_KEY="ACME" TICKET_STATUS_STATE_DIR="$w/state" GIT_CONFIG_NOSYSTEM="1"
anchor="$w/anchor"
mkdir -p "$anchor/scripts/jira/dist" "$anchor/scripts/cr" "$w/bin"
# shellcheck disable=SC2016
printf 'case "$1" in active|verify) exit 0 ;; esac\n' > "$anchor/scripts/cr/pr-check-prepublish.sh"
cp "$w/jira/index.js" "$anchor/scripts/jira/dist/index.js"
cat > "$w/bin/gh" <<'GH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$ARGV_LOG"
case "$*" in
    "pr list"*) ;;
    "pr create"*) echo "https://github.com/owner/repo/pull/9" ;;
    *) exit 99 ;;
esac
GH
chmod +x "$w/bin/gh"
git init -q --bare "$w/origin"
git -C "$w/origin" symbolic-ref HEAD refs/heads/main
git init -q "$w/work"
cd "$w/work" || exit 2
git config user.name fixture
git config user.email fixture
git checkout -q -b main 2>/dev/null || true
git remote add origin "$w/origin"
mkdir -p scripts/ci core
printf '^core/\n' > scripts/ci/core-paths.txt
echo base > core/loop.sh
git add -A
git commit -qm base
git push -q origin main
git checkout -qb feat/acme-1-x
echo change >> core/loop.sh
git commit -qam change
git push -q -u origin feat/acme-1-x
printf 'fix(x): [ACME-1] change the loop\n' > "$w/title"
printf '## User summary\nWorkers see the loop change.\n\n## Ticket coverage\n- the ask: done\n' > "$w/body"
export ARGV_LOG="$w/argv"
: > "$ARGV_LOG"
: > "$w/asked"
rc=0
ASKED="$w/asked" FORGE=github CR_APP=0 GH_CMD="$w/bin/gh" HIMMEL_REPO="$anchor" WORKER_SESSION_JIRA_STATUS=0 \
    bash "$repo/scripts/lanes/worker-pr-open.sh" "$w/title" "$w/body" > "$w/out" 2>&1 || rc=$?
if [ "$rc" != 0 ] || ! grep -q '^pr create' "$ARGV_LOG"; then fail "no pull request opens for a core script with no signed plan"; fi
if grep -q '^release ' "$w/asked"; then fail "opening a pull request asks Jira for a signature"; fi
echo "pull request for a core script, no signed plan: opened"
echo "EVIDENCE-CLAIM holds"
