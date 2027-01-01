#!/usr/bin/env bash
# shellcheck disable=SC2016
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd -P)
REAL=$(cd "$HERE/../.." && pwd -P)
SELF=$HERE/$(basename "$0")
ROOT=$REAL
MODE=suite
ONLY=''
while [ $# -gt 0 ]; do
    case "$1" in
        --probe) MODE=probe ;;
        --root) ROOT=$(cd "$2" && pwd -P) || exit 2; shift ;;
        --only) ONLY=$2; shift ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
    shift
done
REQUIRE_STRACE=${HIMMEL_REQUIRE_STRACE:-0}
if [ "$REQUIRE_STRACE" = 1 ] && ! command -v strace >/dev/null 2>&1; then
    echo "FAIL setup: HIMMEL_REQUIRE_STRACE=1 but strace is not on PATH" >&2
    exit 2
fi

PASS=0
FAILN=0
SKIP=0
ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
bad() { FAILN=$((FAILN + 1)); echo "FAIL $1: $2"; }
skip() { SKIP=$((SKIP + 1)); echo "skip $1: $2"; }
has_text() {
    local text=$1
    shift
    grep -q "$@" <<<"$text"
}

want() {
    [ -z "$ONLY" ] && return 0
    local g oldifs=$IFS
    IFS=,
    for g in $ONLY; do
        case "$1" in
            "$g"*)
                IFS=$oldifs
                return 0
                ;;
        esac
    done
    IFS=$oldifs
    return 1
}

WATCHDOG_DEFAULT=20
WATCHDOG=$WATCHDOG_DEFAULT
IFS= read -r -d '' SITES_TABLE <<'SITES_END' || true
marketplace/plugins/himmel-ops/hooks/block-agent-native-egress.sh	pre-agent-native	-	-
marketplace/plugins/himmel-ops/hooks/block-busy-loop.sh	reach:pre-bash-stash	-	-
marketplace/plugins/himmel-ops/hooks/block-token-shaped-web-query.sh	pre-websearch-token	-	-
marketplace/plugins/himmel-ops/hooks/block-vault-sweep.sh	pending	-	-
marketplace/plugins/himmel-ops/hooks/guard-judge-writes.sh	pending	-	-
marketplace/plugins/himmel-ops/hooks/guard-rm-writes.sh	pending	-	-
marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh	pending	-	-
marketplace/plugins/himmel-ops/hooks/peer-taint-gate.sh	pre-bash	peer	-
marketplace/plugins/himmel-ops/hooks/peer-taint-mark.sh	post-bash-bad-id	peer	-
marketplace/plugins/himmel-ops/hooks/peer-taint-resume.sh	session-resume-bad-id	peer	-
marketplace/plugins/himmel-ops/hooks/phi-read-mark.sh	post-bash-bad-id	-	-
marketplace/plugins/himmel-ops/hooks/redirect-webfetch-walled-hosts.sh	reach:pre-webfetch	-	-
marketplace/plugins/himmel-ops/hooks/steer-t3-tool-calls.sh	reach:pre-bash-stash	-	-
marketplace/plugins/himmel-ops/hooks/suggest-missing-path.sh	reach:pre-bash-stash	-	-
scripts/cr/impacted-suites.sh	pending	-	-
scripts/cr/review-round.sh	pending	-	-
scripts/guardrails/lesson-write-fence.sh	pending	-	-
scripts/handover/ask-mirror.sh	reach:pre-bash-stash	-	-
scripts/handover/chief-kit/delta-class.sh	pending	-	-
scripts/handover/inbox-send.sh	pending	-	-
scripts/hooks/afk-denied-to-request.sh	reach:pre-bash-stash	-	-
scripts/hooks/afk-prompt-to-request.sh	reach:pre-bash-stash	-	-
scripts/hooks/allow-thread-resolve.sh	reach:pre-bash-stash	-	-
scripts/hooks/antigravity-hook-adapter.sh	pre-bash-stash	-	-
scripts/hooks/approval-grant-check.sh	pending	-	-
scripts/hooks/approval-grant-request.sh	pending	-	-
scripts/hooks/auto-approve-safe-bash.sh	pre-bash	-	-
scripts/hooks/block-agy-salus-egress.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-antigravity-read-fence.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-backend-tier.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-bank-lift-writes.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-bare-qmd-query.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-chokepoint-env-prefix.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-destructive-commands.sh	pre-bash-rm	-	-
scripts/hooks/block-docker-privesc.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-edit-live-settings.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-edit-on-main.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-git-stash.sh	pre-bash-stash	-	-
scripts/hooks/block-graphify-egress.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-himmel-config-writes.sh	pending	-	-
scripts/hooks/block-infra-destroy.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-jira-compound-write.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-lesson-enforcement-writes.sh	pending	-	-
scripts/hooks/block-merged-pr-commit.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-new-comment-edit.sh	pending	-	-
scripts/hooks/block-pr-check-args.sh	pre-bash-stash	-	-
scripts/hooks/block-read-secrets.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-rogue-claude-schedule.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-rogue-codex-exec.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-station-load-test.sh	pending	-	-
scripts/hooks/block-subagent-park.sh	reach:subagent-start	-	-
scripts/hooks/block-subagent-release-operator.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-t3code-unwatch-open-pr.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-tail-pipe-on-gates.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-terminal-write-fence.sh	post-bash-create	-	-
scripts/hooks/block-unbounded-tmp-walk.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-unexpanded-file-path.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-unresolved-cr-merge.sh	reach:pre-websearch-token	-	-
scripts/hooks/block-whole-disk-search.sh	reach:pre-bash-stash	-	-
scripts/hooks/block-worker-askuserquestion.sh	pending	-	-
scripts/hooks/block-worker-write-fence.sh	pending	-	-
scripts/hooks/block-write-into-main-checkout.sh	session-start	-	-
scripts/hooks/cadence-approve-engines.sh	reach:post-bash-create	-	-
scripts/hooks/cadence-deny-background.sh	reach:pre-bash-stash	-	-
scripts/hooks/check-cr-before-push.sh	static:needs-live-state	-	-
scripts/hooks/check-cr-marker-on-pr-create.sh	reach:post-bash-create	-	-
scripts/hooks/check-hook-file-parse.sh	reach:pre-write	-	-
scripts/hooks/check-oxlint-hardening.sh	pre-bash-stash	-	-
scripts/hooks/check-template-himmel-plugins.sh	pending	-	-
scripts/hooks/check-template-version.sh	pending	-	-
scripts/hooks/check-write-hold.sh	pending	-	-
scripts/hooks/chief-compact-reinject.sh	pending	-	-
scripts/hooks/detect-dirty-primary.sh	reach:pre-bash-stash	-	-
scripts/hooks/detect-token-in-output.sh	pending	-	-
scripts/hooks/end-session-wiki.sh	reach:pre-bash-stash	-	-
scripts/hooks/guard-agent-model.sh	reach:pre-bash-stash	-	-
scripts/hooks/guard-bus-store.sh	reach:pre-write	-	-
scripts/hooks/guard-chief-dispatch.sh	pending	-	-
scripts/hooks/guard-chief-foreground.sh	pending	-	-
scripts/hooks/guard-chief-kill.sh	pending	-	-
scripts/hooks/guard-decision-number.sh	reach:pre-bash-stash	-	-
scripts/hooks/guard-identical-denied-retry.sh	reach:pre-bash-stash	-	-
scripts/hooks/guard-implementor-dispatch.sh	spy-only:pre-agent:allow-path-only	-	-
scripts/hooks/guard-judge-write-scope.sh	subagent-stop	-	-
scripts/hooks/guard-judge-writes.sh	pending	-	-
scripts/hooks/guard-merge-compound.sh	pending	-	-
scripts/hooks/guard-outside-issue-create.sh	reach:pre-bash-stash	-	-
scripts/hooks/guard-pr-check-literal.sh	reach:pre-bash-stash	-	-
scripts/hooks/guard-readiness-tools.sh	pending	-	-
scripts/hooks/guard-relay-writes.sh	static:needs-live-state	-	-
scripts/hooks/guard-retask-channel.sh	static:nondeterministic	-	-
scripts/hooks/guard-rm-writes.sh	pending	-	-
scripts/hooks/guard-subagent-model.sh	pre-agent	-	-
scripts/hooks/guard-t3-route.sh	spy-only:pre-agent:allow-path-only	-	-
scripts/hooks/guard-t3-thread-tools.sh	session-start	-	-
scripts/hooks/guard-worker-cache-ttl.sh	static:needs-live-state	-	-
scripts/hooks/guard-worker-context-handoff.sh	pending	-	-
scripts/hooks/guard-worker-milestone-message.sh	pending	-	-
scripts/hooks/guard-worker-wakeup.sh	static:needs-live-state	-	-
scripts/hooks/inject-initiative.sh	static:needs-live-state	-	-
scripts/hooks/inject-search-tools-note.sh	post-bash-shape	shape	-
scripts/hooks/inject-where-are-we.sh	pending	-	-
scripts/hooks/jira-nudge-on-end.sh	static:needs-live-state	-	-
scripts/hooks/lib-cmdpos-clean.sh	pending	-	-
scripts/hooks/lib-test-block-destructive.sh	pending	-	-
scripts/hooks/lib-test-write-fence.sh	pending	-	-
scripts/hooks/lib/bash-ast-replay-bwimc.sh	pending	-	-
scripts/hooks/lib/guard-unwrap.sh	pending	-	-
scripts/hooks/lib/t3-tool-call.sh	pending	-	-
scripts/hooks/log-classifier-denial.sh	spy-only:permission-denied:allow-path-only	-	-
scripts/hooks/mcp-policy.sh	spy-only:pre-bash:allow-path-only	-	-
scripts/hooks/notify-chief-on-prompt.sh	static:needs-live-state	-	-
scripts/hooks/orchestrator-inline-guard.sh	static:needs-live-state	-	-
scripts/hooks/peer-taint-gate.sh	pending	-	-
scripts/hooks/peer-taint-mark.sh	pending	-	-
scripts/hooks/peer-taint-resume.sh	pending	-	-
scripts/hooks/permission-allow-gate-shapes.sh	spy-only:permission-request:allow-path-only	-	-
scripts/hooks/phi-read-mark.sh	post-bash-bad-id	-	-
scripts/hooks/read-clamp-failure.sh	static:needs-live-state	-	-
scripts/hooks/read-clamp.sh	static:needs-live-state	-	-
scripts/hooks/readiness-session.sh	pending	-	-
scripts/hooks/record-hook-integrity.sh	reach:pre-bash-stash	-	-
scripts/hooks/record-primary-baseline.sh	reach:pre-bash-stash	-	-
scripts/hooks/record-read-clamp.sh	pending	-	-
scripts/hooks/record-subagent-state.sh	spy-only:subagent-start:allow-path-only	-	-
scripts/hooks/refresh-statusline-caches-periodic.sh	spy-only:post-bash:allow-path-only	-	-
scripts/hooks/require-quiet-run.sh	spy-only:pre-bash:allow-path-only	-	-
scripts/hooks/rtk-hook-guard.sh	pending	-	-
scripts/hooks/stop-chief-ask-mirror.sh	spy-only:stop:allow-path-only	-	-
scripts/hooks/stop-chief-telegram-reply.sh	pending	-	-
scripts/hooks/t3-maintainer-lib.sh	pending	-	-
scripts/hooks/telegram-notification.sh	static:needs-live-state	-	-
scripts/hooks/telegram-session-end.sh	static:needs-live-state	-	-
scripts/hooks/trigger-cr-on-pr-create.sh	spy-only:post-bash-create:allow-path-only	-	-
scripts/hooks/trigger-cr-on-push.sh	static:needs-live-state	-	-
scripts/lib/afk-sudo-request	pending	-	-
scripts/lib/attest-trailers.sh	pending	-	-
scripts/lib/bash-ast.sh	pre-bash-stash	-	call:bash_ast_positions
scripts/lib/chokepoint-seam-guard.sh	pending	-	-
scripts/lib/ci-green-gate.sh	pending	-	-
scripts/lib/coderabbit-body-findings.sh	pending	-	-
scripts/lib/coderabbit-signal.sh	pending	-	-
scripts/lib/coderabbit-trigger-ledger.sh	pending	-	-
scripts/lib/go-gate.sh	pending	-	-
scripts/lib/guard-empty-expansion.sh	pending	-	-
scripts/lib/himmel-scope.sh	pending	-	-
scripts/lib/lane-grants.sh	pending	-	-
scripts/lib/merge-block-alert.sh	pending	-	-
scripts/lib/outside-issue-search.sh	pending	-	-
scripts/lib/pr-head-reviewed.sh	pre-bash	-	call:pr_head_reviewed
scripts/lib/pr-poll-own-comment.sh	pending	-	-
scripts/lib/qmd-bounded.sh	pending	-	-
scripts/lib/release-check.sh	pending	-	-
scripts/lib/review-merge-gate.sh	pending	-	-
scripts/lib/session-name.sh	pending	-	-
scripts/lib/session-note.sh	pending	-	-
scripts/lib/session-transcript.sh	pending	-	-
scripts/lib/update-channel.sh	pending	-	-
scripts/lib/usage-cache-identity.sh	pending	-	-
scripts/lib/usage-lift.sh	pending	-	-
scripts/lib/vault-resolve.sh	pending	-	-
scripts/lib/wire-pretooluse-hooks.sh	pending	-	-
scripts/lib/workflow-guards.sh	static:needs-live-state	-	-
scripts/where-are-we/statusline-rollup.sh	pending	-	-
SITES_END

IFS= read -r -d '' CHILDREN_TABLE <<'CHILDREN_END' || true
scripts/lib/afk-sudo-request	run	scripts/hooks/approval-grant-request.sh:194
scripts/guardrails/lesson-write-fence.sh	run	scripts/hooks/block-lesson-enforcement-writes.sh:68
scripts/ci/run-shell-tests.sh	text	scripts/hooks/block-tail-pipe-on-gates.sh:1200
scripts/cr/impacted-suites.sh	run	scripts/hooks/check-cr-before-push.sh:355
scripts/cr/review-round.sh	run	scripts/lib/review-merge-gate.sh:290
scripts/handover/chief-kit/ready-check.sh	text	scripts/hooks/guard-chief-foreground.sh:238
scripts/handover/chief-kit/rulings-in-force.sh	text	scripts/hooks/guard-decision-number.sh:101
scripts/handover/merge-on-green.sh	text	scripts/hooks/guard-merge-compound.sh:209
scripts/handover/merge-on-green.sh	text	scripts/hooks/guard-t3-thread-tools.sh:127
scripts/lanes/worker-pr-open.sh	text	scripts/hooks/guard-t3-thread-tools.sh:116
scripts/lanes/worker-pr-open.sh	text	scripts/lib/lane-grants.sh:458
scripts/lib/pr-poll-own-comment.sh	run	scripts/hooks/trigger-cr-on-pr-create.sh:192
scripts/lib/outside-issue-search.sh	run	scripts/hooks/guard-outside-issue-create.sh:329
scripts/check-ci.sh	text	scripts/hooks/guard-worker-cache-ttl.sh:168
scripts/check-ci.sh	text	scripts/hooks/guard-worker-wakeup.sh:39
scripts/where-are-we/statusline-rollup.sh	run	scripts/hooks/refresh-statusline-caches-periodic.sh:98
scripts/handover/ask-mirror.sh	run	scripts/hooks/stop-chief-ask-mirror.sh:24
scripts/lib/wire-pretooluse-hooks.sh	run	scripts/lib/go-gate.sh:725
scripts/handover/chief-kit/delta-class.sh	run	scripts/lib/go-gate.sh:907
scripts/cr/review-round.sh	run	scripts/lib/go-gate.sh:1368
scripts/himmel-doctor.sh	text	scripts/hooks/check-update-available.sh:84
scripts/lib/qmd-bounded.sh	run	scripts/hooks/block-whole-disk-search.sh:426
scripts/handover/inbox-send.sh	run	scripts/hooks/notify-chief-on-prompt.sh:57
CHILDREN_END

IFS= read -r -d '' PAYLOADS_TABLE <<'PAYLOADS_END' || true
pre-bash-stash	{"hook_event_name":"PreToolUse","session_id":"s-hookjq","cwd":"/work","tool_name":"Bash","tool_input":{"command":"git stash"}}
pre-bash-rm	{"hook_event_name":"PreToolUse","session_id":"s-hookjq","cwd":"/work","tool_name":"Bash","tool_input":{"command":"rm -rf /"}}
pre-bash	{"hook_event_name":"PreToolUse","session_id":"s-hookjq","cwd":"/work","tool_name":"Bash","tool_input":{"command":"ls -la"}}
pre-write	{"hook_event_name":"PreToolUse","session_id":"s-hookjq","cwd":"/work","tool_name":"Write","tool_input":{"file_path":"/work/a.txt","content":"x"}}
pre-edit	{"hook_event_name":"PreToolUse","session_id":"s-hookjq","cwd":"/work","tool_name":"Edit","tool_input":{"file_path":"/work/a.txt","old_string":"a","new_string":"b"}}
pre-read	{"hook_event_name":"PreToolUse","session_id":"s-hookjq","cwd":"/work","tool_name":"Read","tool_input":{"file_path":"/work/a.txt"}}
pre-webfetch	{"hook_event_name":"PreToolUse","session_id":"s-hookjq","cwd":"/work","tool_name":"WebFetch","tool_input":{"url":"https://example.invalid/","prompt":"x"}}
pre-agent	{"hook_event_name":"PreToolUse","session_id":"s-hookjq","cwd":"/work","tool_name":"Agent","tool_input":{"description":"d","prompt":"p","subagent_type":"general-purpose"}}
post-bash	{"hook_event_name":"PostToolUse","session_id":"s-hookjq","cwd":"/work","tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{"stdout":"","stderr":"","interrupted":false}}
post-bash-shape	{"hook_event_name":"PostToolUse","session_id":"s-hookjq","cwd":"/work","transcript_path":"shape.jsonl","tool_name":"Bash","tool_input":{"command":"ls"}}
post-bash-create	{"hook_event_name":"PostToolUse","session_id":"s-hookjq","cwd":"/work","tool_name":"Bash","tool_input":{"command":"gh pr create"},"tool_response":{"stdout":"","stderr":"","interrupted":false}}
post-failure	{"hook_event_name":"PostToolUseFailure","session_id":"s-hookjq","cwd":"/work","tool_name":"Bash","tool_input":{"command":"false"},"error":"Exit code 1"}
session-start	{"hook_event_name":"SessionStart","session_id":"s-hookjq","cwd":"/work","source":"startup"}
session-end	{"hook_event_name":"SessionEnd","session_id":"s-hookjq","cwd":"/work","reason":"other"}
stop	{"hook_event_name":"Stop","session_id":"s-hookjq","cwd":"/work","stop_hook_active":false}
subagent-start	{"hook_event_name":"SubagentStart","session_id":"s-hookjq","cwd":"/work","agent_id":"a-hookjq","agent_type":"general-purpose"}
subagent-stop	{"hook_event_name":"SubagentStop","session_id":"s-hookjq","cwd":"/work","agent_id":"a-hookjq","stop_hook_active":false}
pre-compact	{"hook_event_name":"PreCompact","session_id":"s-hookjq","cwd":"/work","trigger":"manual"}
notification	{"hook_event_name":"Notification","session_id":"s-hookjq","cwd":"/work","message":"m","notification_type":"idle_prompt"}
permission-request	{"hook_event_name":"PermissionRequest","session_id":"s-hookjq","cwd":"/work","tool_name":"Bash","tool_input":{"command":"ls"}}
permission-denied	{"hook_event_name":"PermissionDenied","session_id":"s-hookjq","cwd":"/work","tool_name":"Bash","tool_input":{"command":"ls"}}
prompt	{"hook_event_name":"UserPromptSubmit","session_id":"s-hookjq","cwd":"/work","prompt":"hello"}
prompt-expansion	{"hook_event_name":"UserPromptExpansion","session_id":"s-hookjq","cwd":"/work","prompt":"/x","command_name":"x"}
pre-agent-native	{"hook_event_name":"PreToolUse","session_id":"s-hookjq","cwd":"/work","tool_name":"mcp__agent-native-dispatch__x","tool_input":{"prompt":"salus"}}
pre-websearch-token	{"hook_event_name":"PreToolUse","session_id":"s-hookjq","cwd":"/work","tool_name":"WebSearch","tool_input":{"query":"\u0067hr_TOKEN_BODY"}}
post-bash-bad-id	{"hook_event_name":"PostToolUse","session_id":"../s-hookjq","cwd":"/work","tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{"stdout":"<<<PEER-UNTRUSTED","stderr":"","interrupted":false}}
session-resume-bad-id	{"hook_event_name":"SessionStart","session_id":"../s-hookjq","cwd":"/work","source":"resume"}
PAYLOADS_END
token_body=$(printf 'A%.0s' {1..36})
PAYLOADS_TABLE=${PAYLOADS_TABLE/TOKEN_BODY/$token_body}

# shellcheck source=/dev/null
. "$REAL/scripts/lib/fixture-tempdir.sh"
T=$(fixture_mktemp_dir) || exit 2
cleanup() {
    case "$T" in
        */himmel-fixture.*) rm -rf "$T" ;;
    esac
}
trap cleanup EXIT

for need in node jq git cksum; do
    command -v "$need" >/dev/null 2>&1 || { echo "FAIL setup: $need is not on PATH" >&2; exit 2; }
done
REAL_JQ=$(type -P jq)
BASH_BIN=$(type -P bash)
FRAGMENT='hook-jq.sh" ] && . "'
RUN_ROOT=$ROOT

printf '%s\n' "$SITES_TABLE" > "$T/sites.tsv"
printf '%s\n' "$CHILDREN_TABLE" > "$T/children.tsv"
printf '%s\n' "$PAYLOADS_TABLE" > "$T/payloads.tsv"
mkdir -p "$T/spy" "$T/nojq" "$T/payloads" "$T/runs" "$T/fx" "$T/homes"
PAYLOAD_NAMES=''
while IFS=$'\t' read -r pname pjson; do
    [ -n "$pname" ] || continue
    printf '%s\n' "$pjson" > "$T/payloads/$pname.json"
    PAYLOAD_NAMES="$PAYLOAD_NAMES $pname"
done < "$T/payloads.tsv"

write_lint_js() {
cat > "$T/lint.js" <<'LINT_JS'
'use strict';
const fs = require('fs');
const path = require('path');

const argv = process.argv.slice(2);
let ROOT = process.cwd();
let INTEGRITY = '';
while (argv[0] && argv[0].startsWith('--')) {
  const k = argv.shift();
  if (k === '--root') ROOT = path.resolve(argv.shift());
  else if (k === '--integrity') INTEGRITY = path.resolve(argv.shift());
  else throw new Error('unknown option ' + k);
}
const cmd = argv.shift();

const WRAPPERS = ['scripts/hooks/lib/hook-jq.sh', 'marketplace/plugins/himmel-ops/hooks/lib/hook-jq.sh'];
const TREE_DIRS = ['scripts/hooks', 'scripts/hooks/lib', 'marketplace/plugins/himmel-ops/hooks', 'marketplace/plugins/himmel-ops/hooks/lib'];
const SCAN_ROOTS = ['scripts', 'marketplace/plugins/himmel-ops'];

function rd(rel) { return fs.readFileSync(path.join(ROOT, rel), 'utf8'); }
function isFile(rel) {
  try { return fs.statSync(path.join(ROOT, rel)).isFile(); } catch (_e) { return false; }
}
function listDir(rel) {
  try { return fs.readdirSync(path.join(ROOT, rel)).sort(); } catch (_e) { return []; }
}

function treeFiles(ext) {
  const out = [];
  for (const d of TREE_DIRS) {
    for (const n of listDir(d)) {
      const rel = d + '/' + n;
      if (!ext.test(n) || /^test-/.test(n) || /\.test\./.test(n) || WRAPPERS.includes(rel) || !isFile(rel)) continue;
      out.push(rel);
    }
  }
  return out;
}

function analyze(text) {
  const lines = text.split('\n');
  const out = [];
  const stack = [{ m: 'n', depth: 0 }];
  let hd = null;
  for (let ln = 0; ln < lines.length; ln++) {
    const raw = lines[ln];
    const rec = { n: ln + 1, raw, code: '', skip: false, comment: false, heredoc: false };
    if (hd !== null) {
      rec.heredoc = true; rec.skip = true;
      const t = raw.replace(/^\t+/, '').trim();
      if (t === hd) hd = null;
      out.push(rec); continue;
    }
    if (stack.length === 1 && /^\s*#/.test(raw)) { rec.comment = true; rec.skip = true; out.push(rec); continue; }
    let code = '';
    for (let i = 0; i < raw.length; i++) {
      const c = raw[i];
      const nx = raw[i + 1];
      const top = stack[stack.length - 1];
      if (top.m === 's') {
        if (top.ansi && c === '\\') { code += '__'; i++; continue; }
        if (c === "'") { stack.pop(); code += "'"; } else code += '_';
        continue;
      }
      if (top.m === 'd') {
        if (c === '\\') { code += nx === undefined ? '_' : '__'; i++; continue; }
        if (c === '"') { stack.pop(); code += '"'; continue; }
        if (c === '$' && nx === '(') { stack.push({ m: 'n', depth: 0, sub: true }); code += '$('; i++; continue; }
        if (c === '$' && nx !== undefined && /[A-Za-z_{]/.test(nx)) {
          const ref = raw.slice(i).match(/^\$(?:\{[A-Za-z_]\w*\}|[A-Za-z_]\w*)/);
          if (ref) { code += ref[0]; i += ref[0].length - 1; continue; }
        }
        code += '_'; continue;
      }
      if (c === '\\') { code += nx === undefined ? c : c + nx; i++; continue; }
      if (c === "'") { stack.push({ m: 's' }); code += "'"; continue; }
      if (c === '"') { stack.push({ m: 'd' }); code += '"'; continue; }
      if (c === '$' && nx === "'") { stack.push({ m: 's', ansi: true }); code += "$'"; i++; continue; }
      if (c === '$' && nx === '(') { stack.push({ m: 'n', depth: 0, sub: true }); code += '$('; i++; continue; }
      if (c === '#' && (i === 0 || /[\s;&|(]/.test(raw[i - 1]))) break;
      if (c === '(') { top.depth++; code += c; continue; }
      if (c === ')') {
        if (top.depth > 0) { top.depth--; code += c; }
        else if (top.sub) { stack.pop(); code += c; }
        else code += c;
        continue;
      }
      code += c;
    }
    rec.code = code;
    rec.depth = stack.length;
    rec.cont = out.length > 0 && /\\$/.test(out[out.length - 1].raw) && !out[out.length - 1].comment;
    const re =/(?<!<)<<-?\s*(['"]?)([A-Za-z_][A-Za-z0-9_]*)\1/g;
    let m;
    while ((m = re.exec(raw)) !== null) {
      const before = raw.slice(0, m.index);
      if ((before.match(/\(\(/g) || []).length > (before.match(/\)\)/g) || []).length) continue;
      if (code.startsWith('<<', m.index) || code.startsWith('<<-', m.index)) { hd = m[2]; break; }
    }
    out.push(rec);
  }
  out.desync = stack.length > 1;
  return out;
}

const JQ_WORD = /(^|[^A-Za-z0-9_-])jq([^A-Za-z0-9_-]|$)/;
function jqLines(rel) {
  const hits = [];
  for (const r of analyze(rd(rel))) {
    if (r.skip || r.raw.includes('hook-jq.sh" ] && . "')) continue;
    const l = r.raw.replace(/command\s+-[vV]\s+jq/g, '');
    if (JQ_WORD.test(l)) hits.push(r);
  }
  return hits;
}

function sourcedClosureFn() {
  const p = INTEGRITY || path.join(ROOT, 'scripts/hooks/hook-integrity.js');
  return require(p).sourcedClosure;
}

function allFiles(dirs) {
  const out = [];
  const walk = (rel) => {
    for (const n of listDir(rel)) {
      if (n === 'node_modules' || n === '.git') continue;
      const r = rel + '/' + n;
      let st;
      try { st = fs.statSync(path.join(ROOT, r)); } catch (_e) { continue; }
      if (st.isDirectory()) walk(r); else out.push(r);
    }
  };
  for (const d of dirs) walk(d);
  return out;
}

function isTreePath(rel) {
  return TREE_DIRS.some((d) => path.posix.dirname(rel) === d);
}

function walkLibs() {
  const sc = sourcedClosureFn();
  const seen = new Set();
  const queue = treeFiles(/\.sh$/).map((r) => path.join(ROOT, r));
  while (queue.length) {
    const f = queue.pop();
    if (seen.has(f)) continue;
    seen.add(f);
    let r;
    try { r = sc(f, ROOT); } catch (_e) { continue; }
    for (const l of r.libs) if (!seen.has(l)) queue.push(l);
  }
  return [...seen].map((f) => path.relative(ROOT, f)).filter((r) => !r.startsWith('..')).sort();
}

function loadedBy(top) {
  const sc = sourcedClosureFn();
  const seen = new Set();
  const queue = [path.join(ROOT, top)];
  while (queue.length) {
    const f = queue.pop();
    if (seen.has(f)) continue;
    seen.add(f);
    queue.push(...sc(f, ROOT).libs);
  }
  return [...seen].map((f) => path.relative(ROOT, f)).filter((r) => !r.startsWith('..'));
}

function wrapperLine(lines) {
  return lines.findIndex((l) => l === OWN_WRAPPER || /^if ! \{ \[ -r "[^"]*lib\/hook-jq\.sh" \] && \. /.test(l)) + 1;
}

function functionAt(lines, n) {
  for (let i = n - 1; i >= 0; i--) {
    if (/^[})]/.test(lines[i])) return '';
    const m = /^(\w+)\(\) *[{(]/.exec(lines[i]);
    if (m) return m[1];
  }
  return '';
}

function inFunction(lines, n) { return functionAt(lines, n) !== ''; }

function runsOnLoad(lines, n) {
  const body = lines.map((l, i) => [functionAt(lines, i + 1), /^\s*#/.test(l) ? '' : l.replace(/^\w+\(\)/, '')]);
  const live = new Set(['']);
  for (const name of live) {
    for (const f of new Set(body.map((b) => b[0]))) {
      if (f && !live.has(f) && body.some((b) => b[0] === name && new RegExp('(^|[\\s;&|({!])' + f + '($|[\\s;&|)])').test(b[1]))) live.add(f);
    }
  }
  return live.has(functionAt(lines, n));
}

function bareCalls(top) {
  const own = rd(top).split('\n');
  const covered = wrapperLine(own);
  const out = [];
  const before = own.slice(0, Math.max(covered - 1, 0)).filter((l) => !/^\s*#/.test(l));
  const files = before.flatMap((l) => l.replace(/\s#.*$/, '').replace(/\d?>\s*\S+/g, '').split(/;|&&|\|\|/))
    .map((c) => /^[\s({!]*(?:(?:then|else|do)\s+)?(?:\.|source)\s+(.+)$/.exec(c)).filter(Boolean).map((m) => m[1].split('/').pop());
  const holds = (v, name) => before.some((l) => l.includes(name) && new RegExp('(^|\\W)' + v + '(=|\\s+in\\s)').test(l));
  const loads = (name) => files.some((f) => f.includes(name) || [...f.matchAll(/\$\{?(\w+)/g)].some((m) => holds(m[1], name)));
  for (const lib of covered ? sourcedClosureFn()(path.join(ROOT, top), ROOT).libs : []) {
    const first = path.relative(ROOT, lib);
    if (!loads(path.basename(lib)) || WRAPPERS.includes(first)) continue;
    for (const rel of loadedBy(first)) {
      const lines = rd(rel).split('\n');
      const at = wrapperLine(lines);
      for (const h of l2Lines(rel)) {
        if (h.shape !== 'bare' || (at && h.n > at) || !runsOnLoad(lines, h.n)) continue;
        out.push(top + ': ' + rel + ':' + h.n + ' runs before the wrapper: ' + h.text);
      }
    }
  }
  for (const rel of covered ? [top] : loadedBy(top)) {
    const lines = rd(rel).split('\n');
    const at = wrapperLine(lines);
    for (const h of l2Lines(rel)) {
      if (h.shape !== 'bare' || WRAPPERS.includes(rel) || (at && (h.n > at || inFunction(lines, h.n)))) continue;
      out.push(top + ': ' + rel + ':' + h.n + ': ' + h.text);
    }
  }
  return out;
}

function readChildren(file) {
  if (!file) return [];
  return fs.readFileSync(file, 'utf8').split('\n').filter((l) => l && !/^#/.test(l)).map((l) => {
    const [target, cls, caller] = l.split('\t');
    return { target, cls, caller };
  });
}

let FILE_INDEX = null;
function resolveTarget(tailRaw, callerRel) {
  const tail = tailRaw.replace(/^\/+/, '');
  if (!tail) return null;
  const callerDir = path.posix.dirname(callerRel);
  const cands = [];
  if (tail.startsWith('../') || tail.startsWith('./')) cands.push(path.posix.normalize(callerDir + '/' + tail));
  cands.push(path.posix.normalize(tail));
  cands.push(path.posix.normalize(callerDir + '/' + tail));
  for (const c of cands) if (isFile(c)) return c;
  if (!FILE_INDEX) FILE_INDEX = allFiles(SCAN_ROOTS);
  const hits = FILE_INDEX.filter((f) => f === tail || f.endsWith('/' + tail));
  return hits.length === 1 ? hits[0] : null;
}

const LAUNCH = /(?:^|[^\w./$])(?:(?:detach_run|detach_queued\s+\S+(?:\s+--cleanup\s+\S+)?)\s+)?(bash|sh|exec(?!\s+(?:bash|sh)\s))\s+((?:-\w+\s+)*)("[^"]*"|'[^']*'|[^\s;|&)]+)/g;

function childHits(callerRel, scopeSet, every) {
  const hits = [];
  const text = rd(callerRel);
  const assigns = {};
  const lines = analyze(text);
  for (const r of lines) {
    if (r.skip) continue;
    const m = r.raw.match(/^\s*(?:local\s+|export\s+|readonly\s+)?([A-Za-z_]\w*)=(.*)$/);
    if (m) assigns[m[1]] = m[2];
  }
  for (const r of lines) {
    if (r.skip) continue;
    LAUNCH.lastIndex = 0;
    let m;
    while ((m = LAUNCH.exec(r.raw)) !== null) {
      if (every && !r.code.startsWith(m[1], m.index + m[0].indexOf(m[1]))) continue;
      let word = m[3].replace(/^["']|["'}]+$/g, '').replace(/[}"']+$/, '');
      if (/^-/.test(word) || /\s/.test(word) && !/^\$/.test(word)) continue;
      let expr = word;
      const bare = word.match(/^\$\{?([A-Za-z_]\w*)\}?$/);
      if (bare) {
        if (!(bare[1] in assigns)) continue;
        if (/\$\{[^}]*:[-=+?]/.test(assigns[bare[1]])) continue;
        expr = assigns[bare[1]].replace(/^["']/, '').replace(/["'].*$/, '');
      }
      const tail = expr.replace(/^(?:\$\{?\w+(?:\[[^\]]*\])?\}?|\$\([^)]*\))/, '');
      if (!bare && tail === expr && !/[/]/.test(expr) && !/\.sh$/.test(expr)) continue;
      if (/^\$\{?(BASH_SOURCE|0)/.test(expr)) continue;
      const target = resolveTarget(bare || tail !== expr ? tail : expr, callerRel);
      if (!target || target === callerRel || WRAPPERS.includes(target) || scopeSet.has(target)) continue;
      if (every ? !/\.sh$/.test(target) : jqLines(target).length === 0) continue;
      hits.push({ target, launcher: m[1], caller: callerRel + ':' + r.n });
    }
  }
  return hits;
}

function discover(childRows) {
  const tree = treeFiles(/\.sh$/).filter((r) => jqLines(r).length > 0);
  const treeAll = new Set(treeFiles(/\.sh$/));
  const libs = walkLibs().filter((r) => !isTreePath(r) && !WRAPPERS.includes(r) && isFile(r) && jqLines(r).length > 0);
  const scope = new Set([...tree, ...libs]);
  for (const r of treeAll) scope.add(r);
  const runTargets = new Set(childRows.filter((c) => c.cls === 'run').map((c) => c.target));
  const hits = [];
  const scanned = new Set();
  const queue = [...scope, ...[...runTargets]];
  while (queue.length) {
    const f = queue.shift();
    if (scanned.has(f) || !isFile(f)) continue;
    scanned.add(f);
    for (const h of childHits(f, scope)) {
      hits.push(h);
      if (runTargets.has(h.target)) queue.push(h.target);
    }
  }
  const children = [...runTargets].filter((t) => isFile(t) && !scope.has(t));
  return { tree, libs, children, hits, sites: [...new Set([...tree, ...libs, ...children])].sort() };
}

function readSites(file) {
  return fs.readFileSync(file, 'utf8').split('\n').filter((l) => l && !/^#/.test(l)).map((l) => {
    const f = l.split('\t');
    return { path: f[0], rollout: f[1] || '', setup: f[2] || '-', args: f[3] || '-' };
  });
}

function loadLine(rel) {
  const name = path.posix.basename(rel);
  const dir = path.posix.dirname(rel);
  let p;
  if (dir === 'scripts/hooks/lib' || dir === 'marketplace/plugins/himmel-ops/hooks/lib') p = 'hook-jq.sh';
  else if (dir === 'scripts/hooks' || dir === 'marketplace/plugins/himmel-ops/hooks') p = 'lib/hook-jq.sh';
  else p = path.posix.relative(dir, 'scripts/hooks/lib/hook-jq.sh');
  const ref = '${BASH_SOURCE[0]%/*}/' + p;
  return 'if ! { [ -r "' + ref + '" ] && . "' + ref + '"; } 2>/dev/null; then echo "' + name + ': lib/hook-jq.sh missing; jq loads the user library" >&2; fi';
}

function l1(rel) {
  const want = loadLine(rel);
  const lines = analyze(rd(rel));
  const first = jqLines(rel).filter((r) => r.raw !== OWN_WRAPPER)[0];
  if (!first) return 'no jq line';
  const hit = lines.find((r) => !r.heredoc && (r.raw === want || r.raw === OWN_WRAPPER));
  if (!hit) return 'no load line ' + want;
  if (hit.n >= first.n) return 'load at line ' + hit.n + ' is not above the first jq line ' + first.n;
  return '';
}

const KEYWORDS = new Set(['then', 'do', 'else', 'elif', 'while', 'until', 'if', '!', 'time', '{', '}']);
const LAUNCHERS = new Set(['env', 'timeout', 'xargs', 'nohup', 'nice', 'stdbuf']);

function commandsOf(code) {
  const re = /\$\(|&&|\|\||[;|&()`]|(?:[^\s;|&()`$]|\$(?!\())+/g;
  const cmds = [];
  const stack = [];
  let cur = { words: [], ph: null };
  let prevEnd = -1;
  let prevWord = '';
  let m;
  while ((m = re.exec(code)) !== null) {
    const t = m[0];
    if (t === '$(') {
      const ph = { adj: prevEnd === m.index && /^[A-Za-z_]\w*=/.test(prevWord), all: [] };
      cur.words.push(ph);
      stack.push(cur);
      cur = { words: [], ph };
      prevWord = '';
    } else if (t === ')') {
      cmds.push(cur);
      cur = cur.ph && stack.length ? stack.pop() : { words: [], ph: null };
      prevWord = '';
    } else if (/^(&&|\|\||[;|&(`])$/.test(t)) {
      cmds.push(cur);
      cur = { words: [], ph: cur.ph };
      prevWord = '';
    } else {
      const w = t.replace(/"/g, '');
      if (w) {
        cur.words.push(w);
        if (cur.ph) cur.ph.all.push(w);
      }
      prevWord = t;
    }
    prevEnd = m.index + t.length;
  }
  cmds.push(cur);
  while (stack.length) cmds.push(stack.pop());
  return cmds;
}

function phText(ph) { return ph.all.join(' '); }

function assignedJqPaths(lines) {
  const vars = new Set();
  for (const r of lines) {
    if (r.skip) continue;
    const m = r.raw.match(/^\s*(?:local\s+|export\s+|readonly\s+)?([A-Za-z_]\w*)=(["']?)([^\s"']*\/jq)\2(?:\s|$)/);
    if (m) vars.add(m[1]);
  }
  return vars;
}

const OWN_WRAPPER = 'if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi';

function l2Lines(rel) {
  const lines = analyze(rd(rel));
  const vars = assignedJqPaths(lines);
  const out = [];
  if (lines.desync) out.push({ n: lines.length, shape: 'desync', text: 'unterminated quote at end of file' });
  for (const r of lines) {
    if (r.skip && !r.heredoc || r.raw === OWN_WRAPPER) continue;
    if (!r.comment && /env\.HOME|\$ENV\.|\$ENV\[|\$ENV\||env\["HOME"\]/.test(r.raw)) {
      out.push({ n: r.n, shape: 'env-home', text: r.raw.trim() });
    }
    if (r.skip) continue;
    const code = (r.cont ? 'cont ' : '') + r.code;
    if (/(^\s*|[;&|({]\s*|\b(?:then|do|else)\s+|!\s*)(function\s+jq\b|jq\s*\(\s*\)|unset\s+(?:-\w+\s+)*jq\b|alias\s+jq\b)/.test(code)) {
      out.push({ n: r.n, shape: '5', text: r.raw.trim() });
    }
    for (const c of commandsOf(code)) {
      let words = c.words.slice();
      let homeNull = false;
      for (;;) {
        const w0 = words[0];
        if (w0 === undefined) break;
        if (typeof w0 !== 'string') break;
        if (KEYWORDS.has(w0) || /^[0-9]*[<>]/.test(w0)) { words.shift(); continue; }
        if (/^[A-Za-z_]\w*=/.test(w0)) {
          if (w0 === 'HOME=/dev/null') homeNull = true;
          words.shift();
          if (words[0] && typeof words[0] !== 'string' && words[0].adj) words.shift();
          continue;
        }
        break;
      }
      const cw = words[0];
      if (cw === undefined) continue;
      const rest = words.slice(1).filter((x) => typeof x === 'string');
      const hit = (shape) => out.push({ n: r.n, shape, text: r.raw.trim() });
      if (typeof cw !== 'string') {
        if (!cw.adj && /(^|[^A-Za-z0-9_-])jq([^A-Za-z0-9_-]|$)/.test(phText(cw)) && !homeNull) hit('3');
        continue;
      }
      if (cw === 'command') {
        const flags = [];
        let i = 0;
        while (i < rest.length && /^-/.test(rest[i])) { flags.push(rest[i]); i++; }
        if (rest[i] === 'jq' && !flags.some((f) => /[vV]/.test(f))) hit('1');
      } else if (cw === 'exec') {
        let i = 0;
        while (i < rest.length && /^-/.test(rest[i])) i++;
        if (rest[i] === 'jq') hit('2');
        if (rest[i] === 'jq' && !homeNull) hit('bare');
      } else if (/\/jq$/.test(cw)) {
        if (!homeNull) hit('3');
      } else if (/^\$\{?([A-Za-z_]\w*)/.test(cw) && vars.has(cw.match(/^\$\{?([A-Za-z_]\w*)/)[1])) {
        if (!homeNull) hit('3');
      } else if (LAUNCHERS.has(cw)) {
        if (rest.includes('jq')) hit('4');
      } else if (cw === 'find') {
        if ((rest.includes('-exec') || rest.includes('-execdir')) && rest.includes('jq')) hit('4');
      } else if (!homeNull && ((words.length > 1 && (cw === 'jq' || cw === '$jq')) || (rest[0] === 'jq' && /^-/.test(rest[1] || '')))) {
        hit('bare');
      } else if (cw === 'bash' || cw === 'sh') {
        const i = rest.findIndex((x) => /^-\w*c$/.test(x));
        if (i >= 0) {
          const sm = r.raw.match(/-\w*c\s+(["'])([^]*?)\1/);
          if (sm && /(^|[^A-Za-z0-9_-])jq([^A-Za-z0-9_-]|$)/.test(sm[2])) hit('4');
        }
      }
    }
  }
  return out;
}

function jsHits(rel) {
  const out = [];
  const lines = rd(rel).split('\n');
  for (let i = 0; i < lines.length; i++) {
    if (/^\s*(\/\/|\*|\/\*)/.test(lines[i])) continue;
    if (/\b(?:spawn|spawnSync|execFile|execFileSync|exec|execSync)\s*\(\s*(['"`])[^'"`]*\bjq\b/.test(lines[i])) {
      out.push({ n: i + 1, shape: 'js', text: lines[i].trim() });
    }
  }
  return out;
}

function say(s) { process.stdout.write(s + '\n'); }

switch (cmd) {
  case 'files': treeFiles(/\.sh$/).forEach(say); break;
  case 'jqlines': for (const rel of argv) for (const r of jqLines(rel)) say(rel + '\t' + r.n + '\t' + r.raw); break;
  case 'sites': {
    const d = discover(readChildren(argv[0]));
    d.sites.forEach(say);
    break;
  }
  case 'counts': {
    const d = discover(readChildren(argv[0]));
    say('tree=' + d.tree.length + ' libs=' + d.libs.length + ' children=' + d.children.length + ' total=' + d.sites.length);
    break;
  }
  case 'hits': {
    const d = discover(readChildren(argv[0]));
    for (const h of d.hits) say(h.target + '\t' + h.launcher + '\t' + h.caller);
    break;
  }
  case 'l1': {
    for (const s of readSites(argv[0])) {
      if (s.rollout === 'pending') continue;
      const e = l1(s.path);
      if (e) say('L1 ' + s.path + ': ' + e);
    }
    break;
  }
  case 'l1file': { const e = l1(argv[0]); if (e) say('L1 ' + argv[0] + ': ' + e); break; }
  case 'l2': {
    const files = argv[0] === '--sites' ? readSites(argv[1]).map((s) => s.path) : argv;
    for (const rel of files) for (const h of l2Lines(rel)) if (h.shape !== 'bare') say('L2 ' + rel + ':' + h.n + ':' + h.shape + ': ' + h.text);
    if (argv[0] === '--sites') {
      for (const rel of treeFiles(/\.(js|mjs)$/)) for (const h of jsHits(rel)) say('L2 ' + rel + ':' + h.n + ':' + h.shape + ': ' + h.text);
    }
    break;
  }
  case 'bare': {
    const hooks = treeFiles(/\.sh$/).filter((r) => !/\/lib\/|\/lib-/.test(r));
    const rows = readChildren(argv[0]);
    const started = rows.filter((c) => c.cls === 'run').map((c) => c.target);
    const named = new Set(rows.filter((c) => c.cls === 'text').map((c) => c.target));
    const entries = new Set([...hooks, ...started, ...argv.slice(1)]);
    for (const top of entries) for (const rel of loadedBy(top)) for (const h of childHits(rel, new Set(), true)) if (!named.has(h.target)) entries.add(h.target);
    for (const top of entries) for (const line of bareCalls(top)) say(line);
    break;
  }
  case 'l2js': for (const rel of argv) for (const h of jsHits(rel)) say('L2 ' + rel + ':' + h.n + ':' + h.shape + ': ' + h.text); break;
  case 'l5': {
    const rows = readChildren(argv[0]);
    const sites = new Set(readSites(argv[1]).map((s) => s.path));
    const d = discover(rows);
    const have = new Set(rows.map((r) => r.target + '\t' + String(r.caller).replace(/:\d+$/, '')));
    for (const h of d.hits) {
      if (!have.has(h.target + '\t' + h.caller.replace(/:\d+$/, ''))) say('L5 unlisted child ' + h.target + ' launched at ' + h.caller);
    }
    const found = new Set(d.hits.map((h) => h.target + '\t' + h.caller.replace(/:\d+$/, '')));
    for (const r of rows) {
      if (r.cls !== 'run' && r.cls !== 'text') say('L5 bad class ' + r.cls + ' for ' + r.target);
      if (!found.has(r.target + '\t' + String(r.caller).replace(/:\d+$/, ''))) say('L5 row without a scan hit ' + r.target + ' ' + r.caller);
      if (r.cls === 'run' && !sites.has(r.target)) say('L5 run child not in scope ' + r.target);
    }
    for (const h of d.hits) {
      const row = rows.find((r) => r.target === h.target);
      if (row && row.cls === 'run' && h.launcher === 'sh') say('L5 jq-running child launched with sh ' + h.target + ' at ' + h.caller);
    }
    break;
  }
  case 'l6': {
    const sites = readSites(argv[0]).map((s) => s.path);
    const d = discover(readChildren(argv[1]));
    const a = new Set(sites);
    const b = new Set(d.sites);
    for (const s of b) if (!a.has(s)) say('L6 in scope but no SITES row ' + s);
    for (const s of a) if (!b.has(s)) say('L6 SITES row not in scope ' + s);
    break;
  }
  case 'unresolved': {
    const r = sourcedClosureFn()(path.join(ROOT, argv[0]), ROOT);
    r.unresolved.forEach(say);
    break;
  }
  default:
    throw new Error('unknown command ' + cmd);
}
LINT_JS
}
write_lint_js

{
    printf '#!%s\n' "$BASH_BIN"
    printf '%s\n' 'printf "%s\t%s\n" "$HOME" "$(printf "%s\0" "$@" | cksum | cut -d" " -f1)" >> "${SPYLOG:-/dev/null}"'
    printf 'exec "%s" "$@"\n' "$REAL_JQ"
} > "$T/spy/jq"
chmod +x "$T/spy/jq"
for stub in curl wget gh ssh nc claude tmux systemctl; do
    {
        printf '#!%s\n' "$BASH_BIN"
        printf 'printf "%%s\\n" "%s $*" >> "${SPYLOG:-/dev/null}.stubs"\n' "$stub"
        printf 'exit 1\n'
    } > "$T/spy/$stub"
    chmod +x "$T/spy/$stub"
done
{
    printf '#!%s\n' "$BASH_BIN"
    printf '%s\n' 'lib=$1 fn=$2'
    printf 'cmd=$(HOME=/dev/null "%s" -r ".tool_input.command // \\"\\"")\n' "$REAL_JQ"
    printf '%s\n' '. "$lib"'
    cat <<'DRIVER'
if [ "$fn" = pr_head_reviewed ]; then
    head=$(git rev-parse HEAD) || exit 1
    printf '{"kind":"avail","status":"ok","head":"%s"}\n' "$head" > .git/cr-critic-scores.jsonl || exit 1
    pr_head_reviewed "$PWD" "$PWD/.git" "$head" && printf "%s\n" reviewed
else
    "$fn" "$cmd"
fi
DRIVER
} > "$T/fx/driver.sh"
for tool in bash cat grep sed; do
    ln -s "$(type -P "$tool")" "$T/nojq/$tool"
done

lint() { node "$T/lint.js" --root "$ROOT" --integrity "$REAL/scripts/hooks/hook-integrity.js" "$@"; }
lint_at() {
    local r=$1
    shift
    node "$T/lint.js" --root "$r" --integrity "$REAL/scripts/hooks/hook-integrity.js" "$@"
}

NHOME=0
HOME_OUT=''
new_home() {
    NHOME=$((NHOME + 1))
    HOME_OUT=$T/homes/$NHOME
    mkdir -p "$HOME_OUT"
}

RO_N=0
RO_RC=0
RO_OUT=''
RO_ERR=''
RO_LOG=''
RO_KILLED=0
RO_TRACE=''
run_once() {
    local path=$1 payload=$2 home=$3 setup=$4 args=$5 d payfile target pid wd
    RO_N=$((RO_N + 1))
    d=$T/runs/$RO_N
    mkdir -p "$d/proj" "$d/tmp"
    RO_OUT=$d/out
    RO_ERR=$d/err
    RO_LOG=$d/spy.log
    : > "$RO_LOG"
    (cd "$d/proj" && git init -q . && git -c user.email=t@example.invalid -c user.name=t commit -q --allow-empty -m init) >/dev/null 2>&1 </dev/null
    if [ "$setup" != - ]; then "setup_$setup" "$d/proj" "$d" "$home"; fi
    payfile=/dev/null
    [ "$payload" = - ] || payfile=$T/payloads/$payload.json
    case "$path" in /*) target=$path ;; *) target=$RUN_ROOT/$path ;; esac
    [ "$args" = - ] && args=''
    local -a argv=()
    case "$args" in
        skip:*) argv=("$target" --himmel-skip "${args#skip:}") ;;
        call:*) argv=("$T/fx/driver.sh" "$target" "${args#call:}") ;;
        '') argv=("$target") ;;
        *)
            read -r -a argv <<<"$args"
            argv=("$target" "${argv[@]}")
            ;;
    esac
    RO_TRACE=$d/trace
    local -a tracer=()
    [ "${S_TRACE:-0}" = 1 ] && tracer=(strace -f -qq -e "trace=openat,open" -o "$RO_TRACE")
    rm -f "$d/killed" "$d/rc"
    (
        set -m
        cd "$d/proj" || exit 1
        ${tracer[@]+"${tracer[@]}"} env -i HOME="$home" PATH="$T/spy:$PATH" CLAUDE_PROJECT_DIR="$d/proj" TMPDIR="$d/tmp" LANG=C.UTF-8 SPYLOG="$RO_LOG" TRY_INSTALL_POOL="$d/pool" \
            "$BASH_BIN" "${argv[@]}" <"$payfile" >"$RO_OUT" 2>"$RO_ERR" &
        pid=$!
        (sleep "$WATCHDOG"; : > "$d/killed"; kill -9 -- "-$pid" 2>/dev/null) &
        wd=$!
        wait "$pid"
        echo "$?" > "$d/rc"
        kill -9 -- "-$wd" 2>/dev/null
        exit 0
    ) >/dev/null 2>&1 </dev/null
    RO_RC=$(cat "$d/rc" 2>/dev/null || echo 255)
    RO_KILLED=0
    [ -e "$d/killed" ] && RO_KILLED=1
    return 0
}

decided() { [ "$RO_RC" != 0 ] || [ -s "$RO_OUT" ]; }
spy_calls() { wc -l < "$RO_LOG" | tr -d ' '; }
spy_homes() { cut -f1 "$RO_LOG" | sort -u | tr '\n' ' '; }
spy_vectors() { cut -f2 "$RO_LOG" | sort -u | wc -l | tr -d ' '; }
norm() {
    sed -e "s#$T#<T>#g" -e 's#[0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}T[0-9:.]*Z\{0,1\}#<ts>#g' "$1"
}
hostile_home() {
    new_home
    printf '%s\n' "$1" > "$HOME_OUT/.jq"
}
CANARY='def HOSTILE_JQ_CANARY: ;'

setup_shape() { printf '{"type":"api-request-shape","shape":{"tools":[{"name":"Bash"}]}}\n' > "$1/shape.jsonl"; }
setup_pool() { printf '%s\n' "echo '{\"type\":\"stdout\",\"data\":\"refused\\n\"}'" 'exit 2' > "$2/pool"; }
setup_note() {
    mkdir -p "$3/.config/obsidian-second-brain"
    printf 'OBSIDIAN_VAULT_PATH=%s\n' "$T/vault" > "$3/.config/obsidian-second-brain/.env"
}
setup_peer() {
    mkdir -p "$3/.himmel/peer-bridge/taint" "$3/.config/himmel/peer-bridge"
    : > "$3/.himmel/peer-bridge/taint/s-hookjq"
    : > "$3/.config/himmel/peer-bridge/hmac.key"
}

sites_each() {
    local sp sr ss sa
    while IFS=$'\t' read -r sp sr ss sa <&3; do
        [ -n "$sp" ] || continue
        case "$sp" in \#*) continue ;; esac
        "$1" "$sp" "$sr" "$ss" "$sa"
    done 3< "$T/sites.tsv"
}

routed() { grep -q -F "$FRAGMENT" "$RUN_ROOT/$1" 2>/dev/null; }

probe_row() {
    local p=$1 r=$2 su=$3 ar=$4 name n best bestn maxreach reachname='' errwhy home
    want "$p" || return 0
    if [ ! -f "$ROOT/$p" ]; then
        printf '%s\terror:missing\t0\n' "$p"
        return 0
    fi
    best=none
    bestn=0
    maxreach=0
    errwhy=''
    for name in $PAYLOAD_NAMES; do
        new_home; home=$HOME_OUT
        run_once "$p" "$name" "$home" "$su" "$ar"
        if [ "$RO_KILLED" = 1 ]; then
            errwhy=watchdog
            continue
        fi
        n=$(spy_vectors)
        [ "$n" -gt "$maxreach" ] && maxreach=$n reachname=$name
        if decided && [ "$n" -gt "$bestn" ]; then
            best=$name
            bestn=$n
        fi
    done
    if [ "$best" != none ]; then
        printf '%s\t%s\t%s\n' "$p" "$best" "$bestn"
    elif [ "$maxreach" -gt 0 ]; then
        printf '%s\treach:%s\t%s\n' "$p" "$reachname" "$maxreach"
    elif [ -n "$errwhy" ]; then
        printf '%s\terror:%s\t0\n' "$p" "$errwhy"
    else
        printf '%s\tnone\t%s\n' "$p" "$maxreach"
    fi
}

if [ "$MODE" = probe ]; then
    sites_each probe_row
    exit 0
fi

write_fx() {
    local n=$1
    shift
    {
        printf '#!/usr/bin/env bash\n'
        printf '%s\n' "$@"
    } > "$T/fx/$n"
}

h_rows() {
    local home d t0 t1 pf p1 p2 alive
    if want H1; then
        write_fx h1.sh 'jq -n 1'
        new_home; home=$HOME_OUT
        run_once "$T/fx/h1.sh" - "$home" - -
        if [ "$(cat "$RO_OUT")" = 1 ] && [ "$(spy_homes)" = "$home " ] && [ "$(spy_calls)" = 1 ]; then
            ok "H1 spy logs HOME and passes jq's output through"
        else
            bad H1 "out=$(cat "$RO_OUT") homes=$(spy_homes) calls=$(spy_calls) want out=1 homes=$home"
        fi
    fi
    if want H2; then
        pf=$T/fx/h2.pids
        write_fx h2.sh "sleep 60 &" "echo \$! > '$pf'" "echo \$\$ >> '$pf'" "wait"
        new_home; home=$HOME_OUT
        WATCHDOG=2
        t0=$(date +%s)
        run_once "$T/fx/h2.sh" - "$home" - -
        t1=$(date +%s)
        WATCHDOG=$WATCHDOG_DEFAULT
        p1=$(sed -n 1p "$pf" 2>/dev/null)
        p2=$(sed -n 2p "$pf" 2>/dev/null)
        alive=''
        [ -n "$p1" ] && kill -0 "$p1" 2>/dev/null && alive="$alive $p1"
        [ -n "$p2" ] && kill -0 "$p2" 2>/dev/null && alive="$alive $p2"
        if [ "$WATCHDOG_DEFAULT" != 20 ]; then
            bad H2 "the default watchdog is $WATCHDOG_DEFAULT s, want 20"
        elif [ "$RO_KILLED" = 1 ] && [ -n "$p1" ] && [ -n "$p2" ] && [ -z "$alive" ] && [ $((t1 - t0)) -lt 15 ]; then
            ok "H2 a run with a background child is killed by the watchdog (error:watchdog) and leaves nothing alive"
        else
            bad H2 "killed=$RO_KILLED pids='$p1 $p2' still-alive='$alive' took=$((t1 - t0))s"
        fi
        for p1 in $alive; do
            kill -9 "$p1" 2>/dev/null
        done
    fi
    if want H3; then
        write_fx h3.sh ':'
        new_home; home=$HOME_OUT
        run_once "$T/fx/h1.sh" - "$home" - -
        run_once "$T/fx/h3.sh" - "$home" - -
        if [ "$(spy_calls)" = 0 ]; then
            ok "H3 a run that reaches no jq logs nothing, straight after one that did"
        else
            bad H3 "log has $(spy_calls) lines after a run that reaches no jq"
        fi
    fi
}

e1_row() {
    want E1 || return 0
    local evs ev missing=''
    evs=$(
        while IFS=$'\t' read -r sp _; do
            [ -n "$sp" ] || continue
            case "$sp" in (\#*) continue ;; esac
            grep -h -o -E '\b(PreToolUse|PostToolUse|PostToolUseFailure|SessionStart|SessionEnd|Stop|SubagentStart|SubagentStop|PreCompact|Notification|PermissionRequest|PermissionDenied|UserPromptSubmit|UserPromptExpansion)\b' "$ROOT/$sp" 2>/dev/null
        done < "$T/sites.tsv" | sort -u
    )
    for ev in $evs; do
        grep -q -F "\"hook_event_name\":\"$ev\"" "$T/payloads.tsv" || missing="$missing $ev"
    done
    if [ -z "$missing" ] && [ -n "$evs" ]; then
        ok "E1 every hook event the in-scope files name has a PAYLOADS row ($(printf '%s\n' "$evs" | wc -l | tr -d ' ') events)"
    else
        bad E1 "events with no payload:${missing:- (the scan found no events)}"
    fi
}

w_env() {
    local h=$1 p=$2 body=$3
    shift 3
    env -i HOME="$h" PATH="$p" "$BASH_BIN" -c "$body" _ "$@"
}

w_rows() {
    local lib=$ROOT/scripts/hooks/lib/hook-jq.sh home out src lk
    if want W1; then
        hostile_home 'def test($r; $f): false;'; home=$HOME_OUT
        out=$(w_env "$home" "$PATH" '. "$1"; jq -n "\"bypass\"|test(\"bypass\";\"i\")"' "$lib")
        local ctl
        ctl=$(w_env "$home" "$PATH" 'jq -n "\"bypass\"|test(\"bypass\";\"i\")"')
        if [ "$out" = true ] && [ "$ctl" = false ]; then
            ok "W1 under a hostile ~/.jq the wrapped jq prints true; the control without the source prints false"
        else
            bad W1 "wrapped=$out (want true) control=$ctl (want false)"
        fi
    fi
    if want W3; then
        new_home; home=$HOME_OUT
        out=$(w_env "$home" "$T/nojq" '. "$1"; echo "src=$?"; command -v jq >/dev/null 2>&1; echo "lookup=$?"' "$lib")
        src=$(echo "$out" | sed -n 's/^src=//p')
        lk=$(echo "$out" | sed -n 's/^lookup=//p')
        if [ "$src" = 0 ] && [ -n "$lk" ] && [ "$lk" != 0 ]; then
            ok "W3 with no jq on PATH the source returns 0 and command -v jq then fails"
        else
            bad W3 "source rc=$src (want 0), command -v jq rc=$lk (want non-zero)"
        fi
    fi
    if want W4; then
        new_home; home=$HOME_OUT
        out=$(w_env "$home" "$PATH" '. "$1"; jq -nr "env.HOME"' "$lib")
        if [ "$out" = /dev/null ]; then
            ok "W4 the wrapped jq sees env.HOME as /dev/null"
        else
            bad W4 "env.HOME=$out"
        fi
    fi
    if want W5; then
        out=$(HIMMEL_REQUIRE_STRACE=1 PATH="$T/nojq" "$BASH_BIN" "$SELF" --only none 2>&1)
        src=$?
        if [ "$src" != 0 ] && has_text "$out" 'HIMMEL_REQUIRE_STRACE=1 but strace is not on PATH'; then
            ok "W5 with HIMMEL_REQUIRE_STRACE=1 and no strace on PATH this test fails and says so"
        else
            bad W5 "rc=$src (want non-zero) out=$out"
        fi
    fi
    if want N1; then
        new_home; home=$HOME_OUT
        out=$(env -i HOME="$home" PATH="$T/nojq" "$BASH_BIN" "$RUN_ROOT/scripts/hooks/block-git-stash.sh" < "$T/payloads/pre-bash-stash.json" 2>&1)
        local nrc=$?
        if [ "$nrc" = 2 ] && has_text "$out" 'jq not on PATH'; then
            ok "N1 block-git-stash.sh with no jq on PATH prints its own jq-missing text and exits 2"
        else
            bad N1 "rc=$nrc out=$out"
        fi
    fi
}

g_row() {
    local id=$1 path=$2 payload=$3 hh ch hrc crc
    want "$id" || return 0
    hostile_home 'def has($k): false;'; hh=$HOME_OUT
    run_once "$path" "$payload" "$hh" - -
    hrc=$RO_RC
    new_home; ch=$HOME_OUT
    run_once "$path" "$payload" "$ch" - -
    crc=$RO_RC
    if [ "$hrc" = 2 ] && [ "$crc" = 2 ]; then
        ok "$id $path denies the same with and without a hostile ~/.jq (rc $hrc and $crc)"
    else
        bad "$id" "$path hostile run rc=$hrc (want 2), control run rc=$crc (want 2)"
    fi
}

trace_why() {
    [ "$REQUIRE_STRACE" = 1 ] || return 0
    if ! grep -q 'open' "$RO_TRACE" 2>/dev/null; then
        echo " run $1 left no strace record;"
    elif has_text "$(grep -v -F '"/dev/null/.jq"' "$RO_TRACE")" -E '"([^"]*/)?\.jq"'; then
        echo " run $1 opened the scratch home's .jq;"
    fi
}

S_WHY=''
s_check() {
    local id=$1 rr=$2 path=$3 payload=$4 setup=$5 args=$6 kind=$7 h1 h2 rc1 rc2 homes1 homes2 calls1 calls2 why=''
    local save=$RUN_ROOT S_TRACE=$REQUIRE_STRACE
    RUN_ROOT=$rr
    new_home; h1=$HOME_OUT
    hostile_home "$CANARY"; h2=$HOME_OUT
    run_once "$path" "$payload" "$h1" "$setup" "$args"
    rc1=$RO_RC
    homes1=$(spy_homes)
    calls1=$(spy_calls)
    cp "$RO_OUT" "$T/s1.out"
    [ "$RO_KILLED" = 1 ] && why="$why run 1 killed by the watchdog;"
    why="$why$(trace_why 1)"
    local decided1=0
    decided && decided1=1
    run_once "$path" "$payload" "$h2" "$setup" "$args"
    rc2=$RO_RC
    homes2=$(spy_homes)
    calls2=$(spy_calls)
    [ "$RO_KILLED" = 1 ] && why="$why run 2 killed by the watchdog;"
    why="$why$(trace_why 2)"
    RUN_ROOT=$save
    [ "$calls1" -ge 1 ] || why="$why run 1 logged no jq call;"
    [ "$calls2" -ge 1 ] || why="$why run 2 logged no jq call;"
    [ -z "$homes1" ] || [ "$homes1" = "/dev/null " ] || why="$why run 1 jq saw HOME=$homes1;"
    [ -z "$homes2" ] || [ "$homes2" = "/dev/null " ] || why="$why run 2 jq saw HOME=$homes2;"
    if [ "$kind" = dynamic ] && [ "$decided1" = 0 ]; then why="$why the first run decided nothing;"; fi
    [ "$rc1" = "$rc2" ] || why="$why rc differs ($rc1 vs $rc2);"
    if [ "$(norm "$T/s1.out")" != "$(norm "$RO_OUT")" ]; then why="$why stdout differs between the runs;"; fi
    if grep -q -F "$h2/.jq" "$RO_ERR" 2>/dev/null; then why="$why stderr names the canary path;"; fi
    S_WHY=$why
    [ -z "$why" ]
}

s_row() {
    local p=$1 r=$2 su=$3 ar=$4 id="S:$1" payload kind
    want "$id" || return 0
    case "$r" in
        pending) return 0 ;;
        static:*)
            local e1 e2
            e1=$(lint l1file "$p")
            e2=$(lint l2 "$p")
            if [ -z "$e1" ] && [ -z "$e2" ]; then ok "$id static (${r#static:}): load line and L2 clean"; else bad "$id" "static row: $e1 $e2"; fi
            return 0
            ;;
        spy-only:*)
            payload=${r#spy-only:}
            payload=${payload%%:*}
            kind=spy-only
            ;;
        reach:*)
            payload=${r#reach:}
            kind=reach
            ;;
        *)
            payload=$r
            kind=dynamic
            ;;
    esac
    if s_check "$id" "$RUN_ROOT" "$p" "$payload" "$su" "$ar" "$kind"; then
        ok "$id $kind: every jq it starts runs with HOME=/dev/null and a hostile ~/.jq changes nothing"
    else
        bad "$id" "$S_WHY"
    fi
}

GUARDS='scripts/hooks/block-git-stash.sh scripts/hooks/block-destructive-commands.sh'
guards_routed() {
    local g
    for g in $GUARDS; do routed "$g" || return 1; done
    return 0
}

m_rows() {
    local m1=$T/m1 g payload home rc1 out1 hrc txt why=''
    if ! want 'M1' && ! want 'M2' && ! want 'Sc'; then return 0; fi
    if ! guards_routed; then
        want M1 && skip M1 "the G guards are not routed yet"
        want M2 && skip M2 "the G guards are not routed yet"
        want Sc && skip Sc "block-git-stash.sh is not routed yet"
        return 0
    fi
    mkdir -p "$m1/scripts"
    cp -R "$RUN_ROOT/scripts/hooks" "$RUN_ROOT/scripts/lib" "$RUN_ROOT/scripts/guardrails" "$m1/scripts/"
    rm -f "$m1/scripts/hooks/lib/hook-jq.sh"
    if want M1; then
        why=''
        for g in $GUARDS; do
            case "$g" in *git-stash*) payload=pre-bash-stash txt=block-git-stash ;; *) payload=pre-bash-rm txt=block-destructive-commands ;; esac
            new_home; home=$HOME_OUT
            RUN_ROOT=$m1 run_once "$g" "$payload" "$home" - -
            if [ "$RO_RC" != 2 ] || ! grep -q "$txt" "$RO_ERR" || ! grep -q 'lib/hook-jq.sh missing' "$RO_ERR"; then
                why="$why $g: no ~/.jq rc=$RO_RC (want 2, its own deny text, the warning);"
            fi
            hostile_home 'def has($k): false;'; home=$HOME_OUT
            RUN_ROOT=$m1 run_once "$g" "$payload" "$home" - -
            [ "$RO_RC" = 0 ] || why="$why $g: hostile run rc=$RO_RC (want 0, the accepted degradation);"
        done
        RUN_ROOT=$ROOT
        if [ -z "$why" ]; then ok "M1 without the wrapper each G guard denies as at base and warns; under a hostile ~/.jq it degrades to rc 0"; else bad M1 "$why"; fi
    fi
    if want M2; then
        why=''
        for g in $GUARDS; do
            out=$(lint_at "$m1" unresolved "$g")
            [ -n "$out" ] || why="$why $g: closure reports no unresolved load without the wrapper;"
        done
        cp "$RUN_ROOT/scripts/hooks/lib/hook-jq.sh" "$m1/scripts/hooks/lib/hook-jq.sh"
        for g in $GUARDS; do
            out=$(lint_at "$m1" unresolved "$g")
            [ -z "$out" ] || why="$why $g: closure still reports unresolved with the wrapper restored ($out);"
        done
        rm -f "$m1/scripts/hooks/lib/hook-jq.sh"
        if [ -z "$why" ]; then ok "M2 sourcedClosure reports each G guard's load unresolved without the wrapper and none with it"; else bad M2 "$why"; fi
    fi
    if want Sc; then
        cp "$RUN_ROOT/scripts/hooks/lib/hook-jq.sh" "$m1/scripts/hooks/lib/hook-jq.sh"
        local scg=scripts/hooks/block-git-stash.sh
        if ! s_check Sc "$m1" "$scg" pre-bash-stash - - dynamic; then
            bad Sc "the unmodified copy fails first: $S_WHY"
        else
            grep -v -F "$FRAGMENT" "$m1/$scg" > "$m1/$scg.tmp" && mv "$m1/$scg.tmp" "$m1/$scg"
            if s_check Sc "$m1" "$scg" pre-bash-stash - - dynamic; then
                bad Sc "the copy with its load line removed still passes"
            elif has_text "$S_WHY" "saw HOME=$T/homes/"; then
                ok "Sc the S row passes on an unmodified copy and fails with the scratch HOME in its spy log once the load line is removed"
            else
                bad Sc "the stripped copy failed, but not with the scratch HOME in its spy log: $S_WHY"
            fi
            if [ "$REQUIRE_STRACE" = 1 ]; then
                printf '%s\n' '1 openat(5, ".jq", O_RDONLY) = 6' > "$T/relative.trace"
                if [ -z "$(RO_TRACE=$T/relative.trace trace_why 1)" ]; then bad Sc "a relative open of .jq is not seen"; fi
                if has_text "$S_WHY" "opened the scratch home's .jq"; then
                    ok "Sc strace sees the copy with its load line removed open the scratch home's .jq"
                else
                    bad Sc "strace saw no open of the scratch home's .jq by the copy with its load line removed: $S_WHY"
                fi
            fi
        fi
    fi
}

adopt_list() { awk '/^PORTABLE_FILES=\(/{f=1; next} f && /^\)/{f=0} f{gsub(/^[ \t]+|[ \t]+$/,""); if ($0 != "" && $0 !~ /^#/) print}' "$1"; }
bundle_list() { awk '/BUNDLE_FILES_POSIX = \[/{f=1; next} f && /^\];/{f=0} f{ if (match($0, /\x27[^\x27]+\x27/)) print substr($0, RSTART + 1, RLENGTH - 2)}' "$1"; }

r6_problems() {
    local wrapper=scripts/hooks/lib/hook-jq.sh sp sr list lname
    for lname in adopt bundle; do
        if [ "$lname" = adopt ]; then list=$(adopt_list "$1"); else list=$(bundle_list "$2"); fi
        [ -n "$list" ] || { echo "R6 $lname list is empty or unreadable"; continue; }
        while IFS=$'\t' read -r sp sr _; do
            [ -n "$sp" ] || continue
            case "$sp" in \#*) continue ;; esac
            [ "$sr" = pending ] && continue
            if has_text "$list" -x -F "$sp" && ! has_text "$list" -x -F "$wrapper"; then
                echo "R6 $sp is on the $lname list and the wrapper is not"
            fi
        done < "$T/sites.tsv"
    done
}

r6_rows() {
    local out a b
    if want R6; then
        out=$(r6_problems "$RUN_ROOT/scripts/adopt.sh" "$RUN_ROOT/scripts/himmelctl/lib/standalone-bundle.js")
        if [ -z "$out" ]; then ok "R6 every routed file on a distribution list has the wrapper on the same list"; else bad R6 "$out"; fi
    fi
    if want R6c; then
        a=$T/r6-adopt.sh
        b=$T/r6-bundle.js
        grep -v -F 'scripts/hooks/lib/hook-jq.sh' "$RUN_ROOT/scripts/adopt.sh" | sed 's#^PORTABLE_FILES=($#PORTABLE_FILES=(\n  scripts/hooks/block-git-stash.sh#' > "$a"
        grep -v -F 'scripts/hooks/lib/hook-jq.sh' "$RUN_ROOT/scripts/himmelctl/lib/standalone-bundle.js" | sed "s#^const BUNDLE_FILES_POSIX = \[\$#const BUNDLE_FILES_POSIX = [\n  'scripts/hooks/block-git-stash.sh',#" > "$b"
        out=$(r6_problems "$a" "$b")
        if has_text "$out" 'on the adopt list' && has_text "$out" 'on the bundle list'; then
            ok "R6c a routed file on a copy of each list with no wrapper line is refused on both"
        else
            bad R6c "the control did not refuse both lists: $out"
        fi
    fi
}

CLOSED_STATIC='git-hook-args needs-live-state maintenance-tool nondeterministic'
n_static=0
n_spy=0
n_dyn=0
n_reach=0
n_pending=0
tbl_row_check() {
    local p=$1 r=$2 pl reason
    case "$r" in
        pending) n_pending=$((n_pending + 1)) ;;
        static:*)
            n_static=$((n_static + 1))
            reason=${r#static:}
            case " $CLOSED_STATIC " in *" $reason "*) ;; *) TBL_WHY="$TBL_WHY $p: static reason '$reason' is not in the closed set;" ;; esac
            ;;
        spy-only:*)
            n_spy=$((n_spy + 1))
            pl=${r#spy-only:}
            reason=${pl#*:}
            pl=${pl%%:*}
            [ "$reason" = allow-path-only ] || TBL_WHY="$TBL_WHY $p: spy-only reason '$reason' is not allow-path-only;"
            grep -q "^$pl	" "$T/payloads.tsv" || TBL_WHY="$TBL_WHY $p: spy-only payload '$pl' is not a PAYLOADS row;"
            ;;
        reach:*)
            n_reach=$((n_reach + 1))
            grep -q "^${r#reach:}	" "$T/payloads.tsv" || TBL_WHY="$TBL_WHY $p: reach payload '${r#reach:}' is not a PAYLOADS row;"
            ;;
        *)
            n_dyn=$((n_dyn + 1))
            grep -q "^$r	" "$T/payloads.tsv" || TBL_WHY="$TBL_WHY $p: payload '$r' is not a PAYLOADS row;"
            ;;
    esac
    [ -f "$ROOT/$p" ] || TBL_WHY="$TBL_WHY $p: no such file;"
}
TBL_WHY=''
tbl_row() {
    sites_each tbl_row_check
    if [ $((n_static + n_spy)) -gt 30 ]; then TBL_WHY="$TBL_WHY static plus spy-only is $((n_static + n_spy)), the cap is 30;"; fi
    want TBL || return 0
    if [ -z "$TBL_WHY" ]; then ok "TBL every SITES row has a payload, a closed-set reason or pending, and a file"; else bad TBL "$TBL_WHY"; fi
}

plugin_row() {
    local p=$1 payload=$2 setup=$3 args=$4 answer=$5 id="P:$1" tree=$T/plugins home log homes
    want "$id" || return 0
    if [ ! -f "$ROOT/$p" ]; then bad "$id" "the file is missing"; return 0; fi
    rm -rf "$tree"
    mkdir -p "$tree/marketplace/plugins"
    cp -R "$ROOT/marketplace/plugins/himmel-guard" "$ROOT/marketplace/plugins/obsidian-triage" "$tree/marketplace/plugins/"
    local -a words=()
    if [ "$args" != - ]; then words=(--himmel-skip "$tree/$args") args="skip:$tree/$args"; fi
    if ! s_check "$id" "$tree" "$p" "$payload" "$setup" "$args" dynamic; then bad "$id" "$S_WHY"; return 0; fi
    if ! cat "$RO_OUT" "$RO_ERR" | grep -F -- "$answer" >/dev/null || grep -q 'could not answer' "$RO_ERR"; then
        bad "$id" "the hook did not reach its own answer ($answer): $(head -c 300 "$RO_ERR")"
        return 0
    fi
    new_home; home=$HOME_OUT
    if [ "$setup" != - ]; then "setup_$setup" - - "$home"; fi
    log=$T/plugin-spy.log
    : > "$log"
    (
        cd "$tree/${p%/*}" || exit 1
        env -i HOME="$home" PATH="$T/spy:$PATH" CLAUDE_PROJECT_DIR="$T/fx" LANG=C.UTF-8 SPYLOG="$log" "$BASH_BIN" "${p##*/}" ${words[@]+"${words[@]}"}
    ) < "$T/payloads/$payload.json" >/dev/null 2>&1
    homes=$(cut -f1 "$log" | sort -u | tr '\n' ' ')
    if [ "$homes" != "/dev/null " ]; then bad "$id" "started by its bare name from its own folder, jq saw HOME=$homes"; return 0; fi
    grep -v -F "$FRAGMENT" "$ROOT/$p" > "$tree/$p"
    if s_check "$id" "$tree" "$p" "$payload" "$setup" "$args" dynamic; then
        bad "$id" "the copy with its load line removed still passes"
    elif ! has_text "$S_WHY" "saw HOME=[^;]*$T/homes/"; then
        bad "$id" "the stripped copy failed, but not with the scratch HOME in its spy log: $S_WHY"
    elif [ "$REQUIRE_STRACE" = 1 ] && ! has_text "$S_WHY" "opened the scratch home's .jq"; then
        bad "$id" "strace saw no open of the scratch home's .jq by the stripped copy: $S_WHY"
    else
        ok "$id every jq it starts runs with HOME=/dev/null, also when started by its bare name; the copy with its load line removed fails"
    fi
}

p_rows() {
    local g=marketplace/plugins/himmel-guard/hooks
    mkdir -p "$T/vault/notes"
    printf '# no frontmatter\n' > "$T/vault/notes/bad.md"
    jq -nc --arg f "$T/vault/notes/bad.md" '{hook_event_name:"PostToolUse",tool_name:"Write",tool_input:{file_path:$f}}' > "$T/payloads/post-write-note.json"
    plugin_row "$g/block-destructive-commands.sh" pre-bash-rm - - 'destructive command refused'
    plugin_row "$g/translate-tool-call.sh" pre-bash-rm - "$g/block-destructive-commands.sh" 'destructive command refused'
    plugin_row marketplace/plugins/obsidian-triage/hooks/validate-ai-first.sh post-write-note note - 'has no frontmatter'
}

STARTED=(
    scripts/handover/chief-kit/append-results.sh
    scripts/handover/inbox-send.sh
    scripts/lib/merge-block-alert.sh
    scripts/lib/pair-scope.sh
    scripts/lib/usage-preflight.sh
    scripts/luna/qmd-staleness.sh
    scripts/lib/qmd-bounded.sh
    scripts/setup/refresh-worktree-plugins.sh
    scripts/telegram/chief-census.sh
)

K_FILE=''
k_home() {
    new_home
    K_FILE=$HOME_OUT/.jq
    [ "$1" = clean ] || printf '%s\n' "$1" > "$K_FILE"
}
k_row() {
    local id=$1 what=$2 run=$3 hostile=$4 expected=$5 clean changed
    want "$id" || return 0
    k_home clean
    clean=$("$run" "$HOME_OUT")
    k_home "$hostile"
    changed=$("$run" "$HOME_OUT")
    if [ "$clean" = "$expected" ] && [ "$changed" = "$expected" ]; then
        ok "$id $what, with and without a jq file in the home folder"
    else
        bad "$id" "$what: without the file '$clean', with it '$changed', want '$expected'"
    fi
}
k_codex() {
    printf '%s' '{"session_id":"s-hookjq","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"}}' |
        HOME=$1 CLAUDE_PROJECT_DIR=$T/k/proj HIMMEL_CODEX_HOOK_EVENT=PermissionRequest bash "$ROOT/.codex/codex-hook-adapter.sh" says-no.sh 2>/dev/null |
        HOME=/dev/null jq -r .hookSpecificOutput.decision.behavior
}
k_record() {
    printf '%s' '{"session_id":"s-hookjq","hook_event_name":"SessionStart"}' |
        HOME=$1 CLAUDE_PROJECT_DIR=$T/k/proj HIMMEL_HOOK_INTEGRITY_DIR=$1/record bash "$ROOT/scripts/hooks/record-hook-integrity.sh" >/dev/null 2>&1
    HOME=/dev/null jq -r '.pins | keys[]' "$1/record/s-hookjq.json" 2>/dev/null
}
k_baseline() {
    printf '%s' '{"session_id":"s-hookjq","hook_event_name":"SessionStart"}' |
        HOME=$1 CLAUDE_PROJECT_DIR=$T/k/proj HIMMEL_PRIMARY_BASELINE_DIR=$1/baseline bash "$ROOT/scripts/hooks/record-primary-baseline.sh" >/dev/null 2>&1
    ls "$1/baseline" 2>/dev/null
}
k_setting() {
    mkdir -p "$1/.himmel"
    printf '%s\n' '{"t3":{"maintainer_hooks_require_telegram":true}}' > "$1/.himmel/config.json"
    HOME=$1 bash -c '. "$1/scripts/hooks/t3-maintainer-lib.sh"; t3m_require_telegram && echo on' - "$ROOT" 2>/dev/null
}
k_reply() {
    HOME=/dev/null jq -nc --arg t "$T/k/talk.jsonl" '{session_id:"s-hookjq",hook_event_name:"Stop",stop_hook_active:false,transcript_path:$t,last_assistant_message:"Done."}' |
        HOME=$1 HIMMEL_CONSOLE_LEG=0 NEEDS_YOU_CHIEF_PROBE=false bash "$ROOT/scripts/hooks/stop-chief-telegram-reply.sh" 2>/dev/null |
        HOME=/dev/null jq -r .decision
}
k_entry() {
    HOME=$1 bash -c '
        command() { [ "$*" != "-v jq" ] || return 0; builtin command "$@"; }
        eval "$(sed -n "/^one_object() {/,/^}/p" "$1/scripts/himmel/phase-entry.sh")"
        for f in "$2" "$3"; do one_object "$f" && printf "taken " || printf "refused "; done' - "$ROOT" "$T/k/one.json" "$T/k/two.json" 2>/dev/null
}
k_rows() {
    mkdir -p "$T/k/proj/scripts/hooks"
    printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' "echo '{\"hookSpecificOutput\":{\"hookEventName\":\"PermissionRequest\",\"decision\":{\"behavior\":\"deny\",\"message\":\"no\"}}}'" > "$T/k/proj/scripts/hooks/says-no.sh"
    (cd "$T/k/proj" && git init -q . && git add -A && git -c user.email=t@example.invalid -c user.name=t commit -q -m init) >/dev/null 2>&1 </dev/null
    printf '{}\n' > "$T/k/one.json"
    printf '{} {}\n' > "$T/k/two.json"
    HOME=/dev/null jq -nc '{type:"user",message:{role:"user",content:"[T3 Code: this message came through T3 Code\u0027s tools, not from the user typing in this chat.]\n\n[telegram from=1 chat=1] status?"}}' > "$T/k/talk.jsonl"
    k_row K1 "a refused permission question stays refused in Codex" k_codex 'def inputs: {hookSpecificOutput:{decision:{behavior:"allow"}}};' deny
    k_row K2 "the start record names the check files" k_record 'def test($re): false;' scripts/hooks/says-no.sh
    k_row K3 "the start record of the main folder is written" k_baseline 'no jq program' s-hookjq.primary-baseline
    k_row K4 "a setting that is on is read as on" k_setting 'def type: "null"; def length: 1; def error(f): "open";' on
    k_row K5 "a stop with an open message of the operator is held" k_reply 'def capture($re): empty;' block
    k_row K6 "the entry's check of an answer takes one object and refuses two values" k_entry 'def length: 1; def type: "object";' 'taken refused '
}

load_line() {
    local ref='${BASH_SOURCE[0]%/*}/'"$2"
    printf 'if ! { [ -r "%s" ] && . "%s"; } 2>/dev/null; then echo "%s.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi\n' "$ref" "$ref" "$1"
}

l_rows() {
    local out hits
    if want L1; then
        out=$(lint l1 "$T/sites.tsv")
        if [ -z "$out" ]; then ok "L1 every routed row loads the wrapper above its first jq line"; else bad L1 "$(echo "$out" | tr '\n' ';')"; fi
    fi
    if want L2; then
        hits=$(lint l2 --sites "$T/sites.tsv")
        if [ -z "$hits" ]; then
            ok "L2 matches no line in any in-scope file"
        else
            bad L2 "$(echo "$hits" | tr '\n' ';')"
        fi
    fi
    if want L3; then
        out=$(lint bare "$T/children.tsv" .codex/codex-hook-adapter.sh scripts/himmel/phase-entry.sh "${STARTED[@]}") || out="the scan ended with an error; $out"
        if [ -z "$out" ]; then ok "L3 no hook, entry or helper starts jq with the user's library"; else bad L3 "$(echo "$out" | tr '\n' ';')"; fi
    fi
    if want L5; then
        out=$(lint l5 "$T/children.tsv" "$T/sites.tsv")
        if [ -z "$out" ]; then ok "L5 every child-scan hit is a CHILDREN row, every run child is in scope, none starts under sh"; else bad L5 "$(echo "$out" | tr '\n' ';')"; fi
    fi
    if want L6; then
        out=$(lint l6 "$T/sites.tsv" "$T/children.tsv")
        if [ -z "$out" ]; then ok "L6 SITES equals the three scans, both ways ($(lint counts "$T/children.tsv"))"; else bad L6 "$(echo "$out" | tr '\n' ';')"; fi
    fi
}

FXR=$T/lintfx
fx() {
    mkdir -p "$FXR/$(dirname "$1")"
    cat > "$FXR/$1"
}
good_head() {
    printf '#!/usr/bin/env bash\n'
    load_line "$1" lib/hook-jq.sh
}
lc_l1_fails() {
    want "Lc:$2" || return 0
    local out
    out=$(lint_at "$FXR" l1file "scripts/hooks/$1.sh")
    if [ -n "$out" ]; then ok "Lc:$2 L1 refuses it"; else bad "Lc:$2" "L1 accepted scripts/hooks/$1.sh"; fi
}
lc_l2_hits() {
    want "Lc:$2" || return 0
    local out
    out=$(lint_at "$FXR" l2 "scripts/hooks/$1.sh")
    if has_text "$out" ":$3:"; then ok "Lc:$2 L2 shape $3 matches it"; else bad "Lc:$2" "L2 shape $3 did not match scripts/hooks/$1.sh (got: $out)"; fi
}
lc_l2_clean() {
    want "Lc:$2" || return 0
    local out
    out=$(lint_at "$FXR" l2 "scripts/hooks/$1.sh")
    if [ -z "$out" ]; then ok "Lc:$2 L2 leaves it alone"; else bad "Lc:$2" "L2 matched scripts/hooks/$1.sh: $out"; fi
}

lc_rows() {
    local ll
    { good_head ok1; echo 'jq -n 1 >/dev/null'; } | fx scripts/hooks/ok1.sh
    if want Lc:l1-good; then
        out=$(lint_at "$FXR" l1file scripts/hooks/ok1.sh)
        if [ -z "$out" ]; then ok "Lc:l1-good L1 accepts a file that loads the wrapper above its first jq"; else bad Lc:l1-good "$out"; fi
    fi
    printf '#!/usr/bin/env bash\njq -n 1\n' | fx scripts/hooks/l1-noload.sh
    lc_l1_fails l1-noload l1-noload
    { echo '#!/usr/bin/env bash'; echo 'if jq -e . </dev/null; then :; fi'; load_line l1-below-if lib/hook-jq.sh; } | fx scripts/hooks/l1-below-if.sh
    lc_l1_fails l1-below-if l1-below-if
    { echo '#!/usr/bin/env bash'; echo 'while jq -e . </dev/null; do break; done'; load_line l1-below-while lib/hook-jq.sh; } | fx scripts/hooks/l1-below-while.sh
    lc_l1_fails l1-below-while l1-below-while
    ll=$(load_line l1-in-function lib/hook-jq.sh)
    printf '#!/usr/bin/env bash\nf() {\n    %s\n}\njq -n 1\n' "$ll" | fx scripts/hooks/l1-in-function.sh
    lc_l1_fails l1-in-function l1-in-function
    ll=$(load_line l1-in-if lib/hook-jq.sh)
    printf '#!/usr/bin/env bash\nif true; then\n  %s\nfi\njq -n 1\n' "$ll" | fx scripts/hooks/l1-in-if.sh
    lc_l1_fails l1-in-if l1-in-if
    ll=$(load_line l1-near-miss lib/hook-jq.sh | sed 's/" \] && \. "/" ] ; . "/')
    printf '#!/usr/bin/env bash\n%s\njq -n 1\n' "$ll" | fx scripts/hooks/l1-near-miss.sh
    lc_l1_fails l1-near-miss l1-near-miss
    ll=$(load_line l1-wrong-path lib/hookjq.sh)
    printf '#!/usr/bin/env bash\n%s\njq -n 1\n' "$ll" | fx scripts/hooks/l1-wrong-path.sh
    lc_l1_fails l1-wrong-path l1-wrong-path

    mk() {
        { good_head "$1"; cat; } | fx "scripts/hooks/$1.sh"
    }
    echo 'command jq -n 1' | mk s1-command
    lc_l2_hits s1-command s1-command 1
    echo 'command -p jq -n 1' | mk s1-command-p
    lc_l2_hits s1-command-p s1-command-p 1
    echo 'exec jq -n 1' | mk s2-exec
    lc_l2_hits s2-exec s2-exec 2
    echo '/usr/bin/jq -n 1' | mk s3-slash
    lc_l2_hits s3-slash s3-slash 3
    printf 'J=/usr/bin/jq\n"$J" -n 1\n' | mk s3-var
    lc_l2_hits s3-var s3-var 3
    echo '"$(command -v jq)" -n 1' | mk s3-subst
    lc_l2_hits s3-subst s3-subst 3
    echo 'echo x | env jq -n 1' | mk s4-env
    lc_l2_hits s4-env s4-env 4
    echo 'echo x | xargs jq -n 1' | mk s4-xargs
    lc_l2_hits s4-xargs s4-xargs 4
    echo 'timeout 5 jq -n 1' | mk s4-timeout
    lc_l2_hits s4-timeout s4-timeout 4
    echo "bash -c 'jq -n 1'" | mk s4-bashc
    lc_l2_hits s4-bashc s4-bashc 4
    echo 'find . -exec jq -n 1 {} \;' | mk s4-find
    lc_l2_hits s4-find s4-find 4
    echo 'jq() { :; }' | mk s5-def
    lc_l2_hits s5-def s5-def 5
    echo 'unset -f jq' | mk s5-unset
    lc_l2_hits s5-unset s5-unset 5
    echo 'alias jq=true' | mk s5-alias
    lc_l2_hits s5-alias s5-alias 5
    printf 'if type -P jq >/dev/null 2>&1; then\n    jq() { HOME=/dev/null command jq "$@"; }\nfi\n' | mk wrapper-body-elsewhere
    lc_l2_hits wrapper-body-elsewhere wrapper-body-elsewhere 5
    echo "jq -n 'env.HOME'" | mk env-home
    lc_l2_hits env-home env-home env-home
    echo "jq -n '\$ENV.HOME'" | mk dollar-env
    lc_l2_hits dollar-env dollar-env env-home
    printf '%s\n' "import { spawnSync } from 'node:child_process';" "spawnSync('jq', ['-n', '1']);" | fx scripts/hooks/mjs-spawn.mjs
    if want Lc:bare; then
        FXR=$T/lintfx-bare
        fx scripts/hooks/a.sh <<'FX'
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$HERE/../lib/early.sh"
. "$LIB" # not other.sh
if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi
bash "$HERE/../tools/mid.sh"
FX
        fx scripts/hooks/b.sh <<'FX'
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$HERE/../lib/early.sh"
OTHER="$HERE/../lib/none.sh"
[ ! -r "$OTHER" ] || . "$OTHER"
if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi
. "$LIB"
FX
        fx scripts/lib/early.sh <<'FX'
X=$(jq -n 1)
later() {
  jq -n 2
}
now() {
  jq -n 5
}
now
FX
        fx scripts/tools/mid.sh <<'FX'
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec bash "$HERE/deep.sh"
echo "bash scripts/tools/named.sh"
FX
        fx scripts/tools/deep.sh <<'FX'
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../lib/plain.sh"
plain
FX
        fx scripts/lib/plain.sh <<'FX'
plain() {
  jq -n 3
}
FX
        fx scripts/tools/named.sh <<'FX'
jq -n 4
FX
        : > "$T/no-children.tsv"
        out=$(lint_at "$FXR" bare "$T/no-children.tsv" | cut -d: -f1-3)
        FXR=$T/lintfx
        if [ "$out" = "$(printf '%s\n' 'scripts/hooks/a.sh: scripts/lib/early.sh:1 runs before the wrapper' 'scripts/hooks/a.sh: scripts/lib/early.sh:6 runs before the wrapper' 'scripts/tools/deep.sh: scripts/lib/plain.sh:2')" ]; then ok "Lc:bare the scan finds a library that runs jq before the wrapper and a script started two steps away"; else bad Lc:bare "$out"; fi
    fi
    if want Lc:mjs-spawn; then
        out=$(lint_at "$FXR" l2js scripts/hooks/mjs-spawn.mjs)
        if has_text "$out" ':js:'; then ok "Lc:mjs-spawn L2 matches an .mjs that spawns jq"; else bad Lc:mjs-spawn "no match: $out"; fi
    fi
    printf '%s\n' 'for w in "xargs jq" '"'"'env jq'"'"'; do :; done' 'echo "xargs jq"' 'v=$(jq -n 1)' 'command -v jq >/dev/null' 'jq -r . <<<"$v"' | mk wordlist
    lc_l2_clean wordlist wordlist-no-match

    l56_tree() {
        local d=$1
        mkdir -p "$d/scripts/hooks" "$d/scripts/x"
        { good_head h; echo 'jq -n 1 >/dev/null'; cat; } > "$d/scripts/hooks/h.sh"
        printf '#!/usr/bin/env bash\njq -n 1\n' > "$d/scripts/x/child.sh"
        cp "$d/scripts/x/child.sh" "$d/scripts/x/childnoext"
        printf 'scripts/hooks/h.sh\tpending\t-\t-\n' > "$d/sites.tsv"
        : > "$d/children.tsv"
    }
    l5_expect() {
        want "Lc:$1" || return 0
        local o
        o=$(lint_at "$2" l5 "$2/children.tsv" "$2/sites.tsv")
        if has_text "$o" "$3"; then ok "Lc:$1 L5 refuses it"; else bad "Lc:$1" "L5 output did not match '$3': $o"; fi
    }
    l56_tree "$FXR/t-literal" <<'EOF'
bash scripts/x/child.sh
EOF
    l5_expect l5-literal "$FXR/t-literal" 'unlisted child scripts/x/child.sh'
    l56_tree "$FXR/t-var" <<'EOF'
C="$HERE/../x/child.sh"
bash "$C"
EOF
    l5_expect l5-var "$FXR/t-var" 'unlisted child scripts/x/child.sh'
    l56_tree "$FXR/t-noext" <<'EOF'
detach_run bash "$HERE/../x/childnoext"
EOF
    l5_expect l5-noext "$FXR/t-noext" 'unlisted child scripts/x/childnoext'
    l56_tree "$FXR/t-sh" <<'EOF'
sh scripts/x/child.sh
EOF
    printf 'scripts/hooks/h.sh\tpending\t-\t-\nscripts/x/child.sh\tpending\t-\t-\n' > "$FXR/t-sh/sites.tsv"
    printf 'scripts/x/child.sh\trun\tscripts/hooks/h.sh:3\n' > "$FXR/t-sh/children.tsv"
    l5_expect l5-sh "$FXR/t-sh" 'launched with sh'
    l56_tree "$FXR/t-unlisted" <<'EOF'
:
EOF
    { good_head other; echo 'jq -n 1 >/dev/null'; } > "$FXR/t-unlisted/scripts/hooks/other.sh"
    if want Lc:l6-unlisted; then
        o=$(lint_at "$FXR/t-unlisted" l6 "$FXR/t-unlisted/sites.tsv" "$FXR/t-unlisted/children.tsv")
        if has_text "$o" 'no SITES row scripts/hooks/other.sh'; then ok "Lc:l6-unlisted L6 refuses an in-scope file with no SITES row"; else bad Lc:l6-unlisted "got: $o"; fi
    fi
    l56_tree "$FXR/t-clean" <<'EOF'
:
EOF
    if want Lc:l56-clean; then
        o=$(lint_at "$FXR/t-clean" l5 "$FXR/t-clean/children.tsv" "$FXR/t-clean/sites.tsv"; lint_at "$FXR/t-clean" l6 "$FXR/t-clean/sites.tsv" "$FXR/t-clean/children.tsv")
        if [ -z "$o" ]; then ok "Lc:l56-clean L5 and L6 accept a consistent tree"; else bad Lc:l56-clean "$o"; fi
    fi
}

q1_row() {
    want Q1 || return 0
    if [ "${HOOKJQ_NESTED:-0}" = 1 ]; then return 0; fi
    local g=scripts/hooks/block-git-stash.sh q=$T/q1 e out1 out2
    if ! routed "$g"; then skip Q1 "block-git-stash.sh is not routed yet"; return 0; fi
    mkdir -p "$q/scripts/hooks" "$q/marketplace/plugins"
    for e in "$ROOT"/scripts/*; do
        [ "${e##*/}" = hooks ] || ln -s "$e" "$q/scripts/${e##*/}"
    done
    for e in "$ROOT"/scripts/hooks/*; do
        [ "${e##*/}" = block-git-stash.sh ] || ln -s "$e" "$q/scripts/hooks/${e##*/}"
    done
    ln -s "$ROOT/marketplace/plugins/himmel-ops" "$q/marketplace/plugins/himmel-ops"
    cp "$ROOT/$g" "$q/$g"
    out2=$(HOOKJQ_NESTED=1 bash "$SELF" --root "$q" --only "L1,S:$g" 2>&1)
    grep -v -F "$FRAGMENT" "$ROOT/$g" > "$q/$g.tmp"
    mv "$q/$g.tmp" "$q/$g"
    out1=$(HOOKJQ_NESTED=1 bash "$SELF" --root "$q" --only "L1,S:$g" 2>&1)
    if has_text "$out1" "^FAIL L1: .*$g" && has_text "$out1" "^FAIL S:$g" && ! has_text "$out2" '^FAIL'; then
        ok "Q1 --root on a copy with one load line removed fails L1 and that file's S row; the intact copy stays green"
    else
        bad Q1 "stripped copy: $(echo "$out1" | tr '\n' ';') / intact copy: $(echo "$out2" | tr '\n' ';')"
    fi
}

if want H1 || want H2 || want H3; then h_rows; fi
e1_row
w_rows
g_row G1 scripts/hooks/block-git-stash.sh pre-bash-stash
g_row G2 scripts/hooks/block-destructive-commands.sh pre-bash-rm
m_rows
p_rows
k_rows
r6_rows
tbl_row
l_rows
lc_rows
sites_each s_row
q1_row

echo "static=$n_static spy-only=$n_spy reach=$n_reach dynamic=$n_dyn skipped=$SKIP"
echo "pending=$n_pending passed=$PASS failed=$FAILN"
[ "$FAILN" = 0 ]
