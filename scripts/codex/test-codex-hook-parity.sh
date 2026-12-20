#!/usr/bin/env bash
# test-codex-hook-parity.sh — drift gate for the Codex hook inventory.
#
# WHY: `.codex/hooks.json` is a hand-maintained re-wiring of himmel's guardrails
# for the Codex lane. It drifts silently: the no-op
# `improve-on-submit` UserPromptSubmit hook was un-wired from `.claude/settings.json` and the
# Codex copy stayed, so every Codex prompt paid a pwsh+cmd+bash spawn chain for a
# guaranteed no-op — and showed up as one of the "UserPromptSubmit hook (failed)"
# lines it showed.
#
# The gate: every guardrail `.codex/hooks.json` wires must EITHER also be wired
# for Claude (project `.claude/settings.json` or a himmel plugin `hooks.json`) OR
# be on the CODEX_ONLY allowlist below, with a stated reason. Adding a Codex hook
# that Claude does not carry now costs one line here — which is the point.
#
# This asserts OUR inventory contract only; it does not run any hook.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1

is_settings_tracked() {
  local dir="$1" path="$2" in_index in_head rc
  command -v git >/dev/null 2>&1 || { echo unknown; return; }
  git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo unknown; return; }

  if git -C "$dir" ls-files --error-unmatch "$path" >/dev/null 2>&1; then
    in_index=yes
  else
    rc=$?
    if [ "$rc" -eq 1 ]; then in_index=no; else in_index=unknown; fi
  fi

  if git -C "$dir" rev-parse --verify -q HEAD >/dev/null 2>&1; then
    if git -C "$dir" rev-parse --verify -q "HEAD:$path" >/dev/null 2>&1; then
      in_head=yes
    else
      rc=$?
      if [ "$rc" -eq 1 ]; then in_head=no; else in_head=unknown; fi
    fi
  else
    rc=$?
    if [ "$rc" -eq 1 ]; then in_head=unborn; else in_head=unknown; fi
  fi

  if [ "$in_index" = yes ] || [ "$in_head" = yes ]; then
    echo tracked
  elif [ "$in_index" = no ] && { [ "$in_head" = no ] || [ "$in_head" = unborn ]; }; then
    echo untracked
  else
    echo unknown
  fi
}

if [ ! -f ".claude/settings.json" ]; then
  if [ "$(is_settings_tracked . .claude/settings.json)" = untracked ]; then
    echo "[SKIP] test-codex-hook-parity.sh — .claude/settings.json not tracked in this checkout (PRIVATE_PATHS entry in scripts/lib/public-clone-paths.sh; the public mirror deliberately omits the operator's live hook wiring, so there is no Claude-side inventory to compare Codex's .codex/hooks.json against)."
    exit 0
  fi
  echo "FAIL - .claude/settings.json is tracked (or its tracked-ness could not be confirmed) in this checkout but missing from the working tree - this is a broken or dirty checkout, not the public-mirror omission (PRIVATE_PATHS only omits the file from the PUBLIC clone; a private checkout's git history always carries it). Restore it, e.g. 'git checkout -- .claude/settings.json', before re-running this suite." >&2
  exit 1
fi

fails=0
assert_empty() {
  if [ -z "${2//[[:space:]]/}" ]; then
    echo "  ok   $1"
  else
    echo "  FAIL $1: $2"
    fails=$((fails + 1))
  fi
}

CODEX_ONLY="block-terminal-write-fence.sh end-session-wiki.sh"

# Claude-side guards that MUST also be wired on Codex. The checks above run only
# from Codex to Claude, so a guard never ported to Codex would pass them silently.
#   peer-taint-*.sh : a session that read peer text is restricted on either harness.
CODEX_PORTED="peer-taint-gate.sh peer-taint-mark.sh peer-taint-resume.sh phi-read-mark.sh guard-t3-thread-tools.sh guard-t3-route.sh block-t3code-unwatch-open-pr.sh"

CLAUDE_END_ONLY=(
  run-node.sh
  himmel-scope.sh
  session-run-hook.ts
  stop-chief-idle-guard.sh
  stop-chief-ask-mirror.sh
  stop-chief-telegram-reply.sh
  readiness-session.sh
  record-subagent-state.sh
)

echo "== codex hook inventory parity =="

claude_end_only="$(printf '%s\n' "${CLAUDE_END_ONLY[@]}")"

# shellcheck disable=SC2016  # the node script is single-quoted on purpose: $ and
report="$(CODEX_ONLY="$CODEX_ONLY" CODEX_PORTED="$CODEX_PORTED" CLAUDE_END_ONLY="$claude_end_only" node -e '
const fs = require("fs"), path = require("path");
const allow = new Set(process.env.CODEX_ONLY.split(/\s+/).filter(Boolean));
const claudeEndAllow = new Set(process.env.CLAUDE_END_ONLY.split(/\s+/).filter(Boolean));

const read = (p) => JSON.parse(fs.readFileSync(p, "utf8"));
const commands = (hooksObj) => {
  const out = [];
  for (const blocks of Object.values(hooksObj.hooks || {}))
    for (const b of blocks)
      for (const h of b.hooks || []) out.push(String(h.command || ""));
  return out;
};
const eventCommands = (hooksObj, events) => {
  const out = [];
  for (const ev of events)
    for (const b of hooksObj.hooks?.[ev] || [])
      for (const h of b.hooks || []) out.push(String(h.command || ""));
  return out;
};
const commandEntries = (hooksObj) => {
  const out = [];
  for (const blocks of Object.values(hooksObj.hooks || {}))
    for (const b of blocks)
      for (const h of b.hooks || []) out.push(h);
  return out;
};
const scriptBasenames = (command) =>
  [...command.matchAll(/([\w.-]+\.(?:sh|ts))/g)].map((m) => m[1]);

// Codex side: command selects the Unix .sh wrapper. One entry may CHAIN several
// guardrails into a single adapter invocation.
const codexJson = read(".codex/hooks.json");
const codex = new Set();
const unparsed = [];
const dupes = [];
for (const h of commandEntries(codexJson)) {
  const c = String(h.command || "");
  if (!c) { unparsed.push(c); continue; }
  const m = c.match(/run-hook\.sh\s+(?:--\S+\s+)*((?:[\w.-]+\.sh)(?:\+[\w.-]+\.sh)*)\s*$/);
  if (!m) { unparsed.push(c); continue; }
  const members = m[1].split("+");
  // A guardrail listed twice in one chain would run twice per tool call.
  const seen = new Set();
  for (const s of members) {
    if (seen.has(s)) dupes.push(s + " in " + m[1]);
    seen.add(s);
    codex.add(s);
  }
}

// Claude side: project settings + every himmel plugin hooks.json.
const claude = new Set();
const sources = [".claude/settings.json"];
const pdir = "marketplace/plugins";
for (const p of fs.existsSync(pdir) ? fs.readdirSync(pdir) : []) {
  const f = path.join(pdir, p, "hooks/hooks.json");
  if (fs.existsSync(f)) sources.push(f);
}
for (const src of sources)
  for (const c of commands(read(src)))
    for (const m of c.matchAll(/([\w.-]+\.sh)/g)) claude.add(m[1]);

// Codex has no Notification/PostToolUseFailure events; docs/internals/
// harness-compat.md marks them as not Codex events, so this
// reverse inventory is only the end-side events both harnesses can express.
const endEvents = ["Stop", "SessionEnd"];
const claudeEnd = new Set();
for (const src of sources)
  for (const c of eventCommands(read(src), endEvents))
    for (const s of scriptBasenames(c)) claudeEnd.add(s);
const codexEnd = new Set();
for (const c of eventCommands(codexJson, endEvents)) {
  const m = c.match(/run-hook\.sh\s+(?:--\S+\s+)*((?:[\w.-]+\.sh)(?:\+[\w.-]+\.sh)*)\s*$/);
  if (m) {
    for (const s of m[1].split("+")) codexEnd.add(s);
    continue;
  }
  for (const s of scriptBasenames(c)) if (s !== "run-hook.sh") codexEnd.add(s);
}

const lines = [];
lines.push("COUNT " + codex.size);
for (const s of [...codex].sort()) {
  if (!fs.existsSync(path.join("scripts/hooks", s))) lines.push("MISSING " + s);
  else if (!claude.has(s) && !allow.has(s)) lines.push("ORPHAN " + s);
}
for (const s of [...allow].sort()) if (!codex.has(s)) lines.push("STALE-ALLOW " + s);
for (const s of process.env.CODEX_PORTED.split(/\s+/).filter(Boolean)) if (!codex.has(s)) lines.push("UNPORTED " + s);
for (const s of [...claudeEnd].sort()) {
  if (!codexEnd.has(s) && !claudeEndAllow.has(s)) lines.push("CLAUDE-END-MISSING " + s);
}
for (const s of [...claudeEndAllow].sort()) {
  if (!claudeEnd.has(s) || codexEnd.has(s)) lines.push("STALE-CLAUDE-END-ALLOW " + s);
}
// One line per offender, `|`-joined by the shell side, so a command containing
// spaces still reads as one item.
for (const c of unparsed) lines.push("UNPARSED " + c);
for (const d of dupes) lines.push("DUPE " + d);

// The point of the dispatcher is ONE chained invocation per tool
// event. That only holds while the PreToolUse matchers stay pairwise DISJOINT:
// two matching blocks means two adapter launches again, and the drift would be
// invisible in a diff. `.*` is exempt by design — it carries auto-arm-on-cap,
// which must fire for every tool AND regardless of an earlier deny, so it is the
// one deliberate second invocation.
const TOOLS = new Set(["Bash", "PowerShell", "Read", "Grep", "Edit", "Write", "MultiEdit",
                       "NotebookEdit", "Agent", "WebFetch", "mcp__plugin_atlassian_atlassian__x",
                       "mcp__t3-code__unwatch_pull_request"]);
const matchers = [];
for (const b of codexJson.hooks.PreToolUse || []) {
  const mt = String(b.matcher || "");
  if (mt === ".*" || mt === "*") continue;
  try { matchers.push([mt, new RegExp("^(?:" + mt + ")$")]); }
  catch (e) { lines.push("BADMATCHER " + mt); }
  // Probing a hard-coded tool list alone would miss an overlap whose only shared
  // tool is one nobody listed. General regex intersection is the wrong size of
  // hammer here, so also probe every LITERAL alternative the matchers themselves
  // name: that is where realistic drift shows up (a matcher widened back to
  // `Bash|PowerShell`, or a new tool named in two blocks).
  for (const alt of mt.split("|")) if (/^[\w.]+$/.test(alt)) TOOLS.add(alt);
}
for (const t of TOOLS) {
  const hit = matchers.filter(([, re]) => re.test(t)).map(([mt]) => mt);
  if (hit.length > 1) lines.push("OVERLAP " + t + "=" + hit.join("/"));
}
console.log(lines.join("\n"));
')"

field() { printf '%s\n' "$report" | sed -n "s/^$1 //p" | tr '\n' "${2:- }"; }

assert_empty "every .codex/hooks.json entry uses the wrapper shape" "$(field UNPARSED '|')"
assert_empty "no guardrail appears twice in one chain" "$(field DUPE '|')"
assert_empty "every PreToolUse matcher is a valid regex" "$(field BADMATCHER '|')"
assert_empty "PreToolUse matchers stay disjoint - one chained invocation per tool" "$(field OVERLAP '|')"

count="$(field COUNT)"; count="${count% }"
if [ -n "$count" ] && [ "$count" -gt 0 ]; then
  echo "  ok   parsed $count guardrail(s) out of .codex/hooks.json"
else
  echo "  FAIL parsed no guardrail out of .codex/hooks.json"
  fails=$((fails + 1))
fi

assert_empty "every Codex-wired guardrail exists under scripts/hooks/" "$(field MISSING)"
assert_empty "no Codex-only guardrail outside the declared allowlist" "$(field ORPHAN)"
assert_empty "no stale CODEX_ONLY allowlist entry" "$(field STALE-ALLOW)"
assert_empty "every CODEX_PORTED guardrail is wired on Codex" "$(field UNPORTED)"
assert_empty "every Claude end-side hook is mirrored to Codex or declared exempt" "$(field CLAUDE-END-MISSING)"
assert_empty "no stale CLAUDE_END_ONLY allowlist entry" "$(field STALE-CLAUDE-END-ALLOW)"

lifecycle="$(node -e '
const h = require(process.cwd() + "/.codex/hooks.json").hooks;
const out = [];
const nogate = ["SessionStart", "UserPromptSubmit", "Stop", "SessionEnd"];
for (const ev of Object.keys(h))
  for (const b of h[ev] || [])
    for (const e of b.hooks || []) {
      const flagged = /\s--lifecycle\s/.test(e.command);
      if (typeof e.timeout !== "number") out.push("NOTIMEOUT " + ev + ":" + e.command);
      // The adapter runs a plus-joined chain SERIALLY with no per-member clamp,
      // so the entry timeout is the only bound the whole chain gets.
      // wired the SessionStart chain at 15s — the largest of the four per-hook
      // timeouts it replaced, against the ~50s those four had between them —
      // which let one slow member eat the budget and drop its siblings.
      // (No apostrophes or backticks here: shellcheck reads this block as a
      // single-quoted shell string and SC2016 fires on both.)
      if (/\s[A-Za-z0-9._-]+\.sh\+/.test(e.command) && e.timeout < 60)
        out.push("SHORTCHAIN " + ev + ":" + e.command);
      if (!nogate.includes(ev)) {
        // The inverse matters more than the forward direction: --lifecycle on a
        // permission-gate hook would turn a fail-closed deny into a bare failure,
        // which Codex fails OPEN on.
        if (flagged) out.push("BADFLAG " + ev + ":" + e.command);
        continue;
      }
      if (!flagged) out.push("NOFLAG " + ev + ":" + e.command);
    }
console.log(out.join("\n"));
')"
lc_field() { printf '%s\n' "$lifecycle" | sed -n "s/^$1 //p" | tr '\n' '|'; }
assert_empty "every Codex hook on every event carries an explicit timeout" "$(lc_field NOTIMEOUT)"
assert_empty "every multi-member Codex chain carries at least a 60s timeout" "$(lc_field SHORTCHAIN)"
assert_empty "every Codex lifecycle hook is marked --lifecycle" "$(lc_field NOFLAG)"
assert_empty "no permission-gate Codex hook is marked --lifecycle" "$(lc_field BADFLAG)"

command -v jq >/dev/null 2>&1 || { echo "FAIL: jq required"; exit 1; }
for v in GIT_STASH_OK ROGUE_SCHEDULE_OK QUIET_RUN_BYPASS EDIT_LIVE_SETTINGS_OK T3_THREAD_TOOLS_OK T3CODE_UNWATCH_OK; do unset "$v"; done
chain_deny() {
  local label="$1" matcher="$2" tool="$3" cmd="$4" want="${5:-}" chain payload out
  chain="$(jq -r --arg m "$matcher" '.hooks.PreToolUse[] | select(.matcher == $m) | .hooks[0].command' .codex/hooks.json \
    | sed -n 's/.*run-hook\.sh --sandbox \([^ ]*\).*/\1/p')"
  payload="$(jq -cn --arg t "$tool" --arg c "$cmd" --arg d "$PWD" \
    '{hook_event_name:"PreToolUse",tool_name:$t,tool_input:{command:$c},cwd:$d}')"
  out="$(printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$PWD" bash .codex/codex-hook-adapter.sh "$chain" 2>&1 || true)"
  case "$out" in
    *'"permissionDecision":"deny"'*)
      case "$out" in
        *"$want"*) echo "  ok   $label";;
        *) echo "  FAIL $label: deny without $want ($out)"; fails=$((fails + 1));;
      esac;;
    *) echo "  FAIL $label: no deny ($out)"; fails=$((fails + 1));;
  esac
}
TMP_T3_STUB="$(mktemp -d -t codex-parity-t3.XXXXXX)" || exit 1
trap 'rm -rf "$TMP_T3_STUB"' EXIT
mkdir -p "$TMP_T3_STUB/wgcfg"
printf '{"policy":{"workflowGuards":{"rogue_claude_schedule":true}}}\n' > "$TMP_T3_STUB/wgcfg/config.json"
chain_deny "Codex Bash chain denies git stash push (block-git-stash)" Bash Bash "git stash push -m x"
chain_deny "Codex PowerShell chain denies git stash push (block-git-stash)" PowerShell PowerShell "git stash push -m x"
HIMMEL_CONFIG_DIR="$TMP_T3_STUB/wgcfg" chain_deny "Codex Bash chain denies a raw crontab claude arm (block-rogue-claude-schedule)" Bash Bash 'echo "0 4 * * * claude go" | crontab -' block-rogue-claude-schedule
HIMMEL_CONFIG_DIR="$TMP_T3_STUB/wgcfg" chain_deny "Codex PowerShell chain denies a raw crontab claude arm (block-rogue-claude-schedule)" PowerShell PowerShell 'echo "0 4 * * * claude go" | crontab -'
chain_deny "Codex Bash chain denies a bare test suite run (require-quiet-run)" Bash Bash "bash scripts/hooks/test-block-git-stash.sh"
chain_deny "Codex Bash chain denies a live settings write (block-edit-live-settings)" Bash Bash "echo x > $HOME/.claude/settings.json"
chain_deny "Codex PowerShell chain denies a live settings write (block-edit-live-settings)" PowerShell PowerShell "echo x > $HOME/.claude/settings.json"

mkdir -p "$TMP_T3_STUB/home/.himmel" "$TMP_T3_STUB/home/.t3/userdata" "$TMP_T3_STUB/bin"
printf '{"providerInstances":{"claudeBypass":{"driver":"claudeAgent","environment":[{"name":"AGENTS_MD_OK","value":"1"}]}}}\n' > "$TMP_T3_STUB/home/.t3/userdata/settings.json"
cat > "$TMP_T3_STUB/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '{"state":"OPEN","mergeStateStatus":"BLOCKED","reviewDecision":""}\n'
EOF
chmod +x "$TMP_T3_STUB/bin/gh"

mcp_chain_deny() {
  local label="$1" tool="$2" args="$3" want="${4:-}" chain payload out
  chain="$(jq -r '.hooks.PreToolUse[] | select(.matcher == "mcp__.*") | .hooks[0].command' .codex/hooks.json \
    | sed -n 's/.*run-hook\.sh --sandbox \([^ ]*\).*/\1/p')"
  payload="$(jq -cn --arg t "$tool" --argjson a "$args" --arg d "$PWD" \
    '{hook_event_name:"PreToolUse",tool_name:$t,tool_input:$a,cwd:$d}')"
  out="$(printf '%s' "$payload" | HOME="$TMP_T3_STUB/home" T3CODE_HOME="$TMP_T3_STUB/home/.t3" PATH="$TMP_T3_STUB/bin:$PATH" CLAUDE_PROJECT_DIR="$PWD" bash .codex/codex-hook-adapter.sh "$chain" 2>&1 || true)"
  case "$out" in
    *'"permissionDecision":"deny"'*"$want"*) echo "  ok   $label";;
    *) echo "  FAIL $label: no deny ($out)"; fails=$((fails + 1));;
  esac
}
mcp_chain_deny "Codex MCP chain denies a bypass T3 instance (guard-t3-thread-tools)" "mcp__t3-code__t3_thread_launch" '{"title":"Work","modelSelection":{"instanceId":"claudeBypass","model":"claude-opus-5-5"}}' "carries a himmel bypass flag"
mcp_chain_deny "Codex MCP chain denies -chief T3 thread title (guard-t3-thread-tools)" "mcp__t3-code__t3_thread_update" '{"action":"rename","title":"ops-chief"}'
mcp_chain_deny "Codex MCP chain denies unwatch on OPEN PR (block-t3code-unwatch-open-pr)" "mcp__t3-code__unwatch_pull_request" '{"url":"https://github.com/o/r/pull/123"}'
mcp_chain_deny "Codex MCP chain denies a Codex-spelled bypass launch (guard-t3-thread-tools)" "mcp__t3_code__t3_thread_launch" '{"title":"Work","modelSelection":{"instanceId":"claudeBypass","model":"claude-opus-5-5"}}' "carries a himmel bypass flag"
mcp_chain_deny "Codex MCP chain denies a Codex-spelled -chief title (guard-t3-thread-tools)" "mcp__t3_code__t3_thread_update" '{"action":"rename","title":"ops-chief"}' "chief-shaped"
mcp_chain_deny "Codex MCP chain denies a direct-server bypass delegate_task (guard-t3-thread-tools)" "mcp__t3_code_direct__delegate_task" '{"task":"x","target":{"providerInstanceId":"claudeBypass"}}' "carries a himmel bypass flag"
mcp_chain_deny "Codex MCP chain denies an off-route codex launch (guard-t3-route)" "mcp__t3_code__t3_thread_launch" '{"title":"Work","message":"ROUTE: build","modelSelection":{"instanceId":"codex","model":"gpt-6.2-astra","options":[{"id":"reasoningEffort","value":"high"}]}}' "gpt-6.3-astra"
mcp_chain_deny "Codex MCP chain denies an unrouted delegate_task (guard-t3-route)" "mcp__t3-code__delegate_task" '{"task":"do work","target":{"providerInstanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"high"}]}}' "has no route"

mcp_chain_deny "Codex MCP chain denies an unrouted delegate_task wrapped in tool_call (guard-t3-route)" "mcp__t3-code__tool_call" '{"name":"delegate_task","arguments":{"task":"do work","target":{"providerInstanceId":"antigravity","model":"gemini-4-neon","options":[{"id":"thought_level","value":"high"}]}}}' "has no route"
mcp_chain_deny "Codex MCP chain denies Carbon on Grok (guard-t3-route)" "mcp__t3_code__t3_thread_launch" '{"title":"Work","message":"ROUTE: design","modelSelection":{"instanceId":"grok","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]}}' "Grok provider uses Grok models (grok-*) only"

if [ "$fails" -eq 0 ]; then echo "OK: all cases passed"; exit 0; fi
echo "FAIL: $fails case(s) failed"; exit 1
