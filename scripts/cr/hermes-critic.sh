#!/usr/bin/env bash
# billed-exempt: a /pr-check stage the PR worker runs deliberately; bank-preflight gated
# scripts/cr/hermes-critic.sh — Orchestrator-Critic reviewer over a branch diff
# Claude implements, a fresh model family reviews: this script
# assembles the final code changes (NEVER the orchestrator's plans/reasoning —
# reviewer isolation, ticket item 3), sends them through the hermes chokepoint
# (scripts/hermes/invoke.sh) under a strict JSON response contract, and
# enforces a fail-closed verdict.
#
# Verdict policy (fail-closed, ticket item 2): any security_concerns or
# logic_errors entry forces passed=false regardless of what the model set.
#
# Bounded auto-fix loop (ticket item 4) lives in the ORCHESTRATOR, not here:
# on exit 1, feed the JSON report back to the implementer, fix, re-run.
# Max 2-3 iterations, then escalate to the operator.
#
# Failure mode (ticket item 5): hermes quota/auth/transport errors exit 3
# (fail-open) with a warning on stderr — the caller falls back to a
# claude-only review and notes that in its summary.
#
# Exit codes:
#   0  review ran, verdict passed=true   (JSON report on stdout)
#   1  review ran, verdict passed=false  (JSON report on stdout)
#   2  usage / not a git repo / empty diff
#   3  hermes transport/auth/quota failure or unparseable response (fail-open)
#
# Usage:
#   hermes-critic.sh [--repo <dir>] [--base <ref>] [--goal "<text>"|--goal-file <p>]
#                    [--model <name>] [--max-pack-bytes <n>]
#
# Defaults: repo = cwd; base = merge-base with the default branch — origin/main,
# origin/master, main, then master in order;
# route = hermes with NO --model, but the HERMES route itself now defaults to
# the critics.json-pinned gpt-6.2-sol/openai-codex (operator
# ruling 2026-08-23) — NOT the himmel_agent hermes profile default (ox-alpha
# today: free, front-tier, temporary; operator ruling 2026-08-22).
# ox-alpha stays the profile
# default for implementation/one-shot dispatch (hermes-oneshot); CR critics
# just no longer ride it. HERMES_CRITIC_MODEL still overrides the pin.
# That default deliberately spends no Claude subscription bank: a claude
# print-mode default would draw the same 5h/weekly bank as interactive use
# with no bank-preflight. `--route claude` is opt-in.
# (The 2026-06-12 nemotron spike default died: no strict JSON obedience on the
# NIM free tier; the 550b ultra took 105s+ on a trivial prompt.)
#
# Bash 3.2 safe (macOS / Git Bash on Windows).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib/prim.sh
. "$SCRIPT_DIR/../lib/prim.sh" || exit 2
INVOKE="$SCRIPT_DIR/../hermes/invoke.sh"

usage() {
    cat >&2 <<'EOF'
Usage: hermes-critic.sh [--repo <dir>] [--base <ref>]
                        [--goal "<text>" | --goal-file <path>]
                        [--route claude|hermes|both] [--implementer <lane>]
                        [--model <name>] [--max-pack-bytes <n>]

Cross-family CR: the reviewer must be a DIFFERENT family than whoever produced
the diff. Routing is by implementer:

  no --implementer and no CRITIC_ROUTE
      -> HERMES reviewer with no --model: defaults to the critics.json-pinned
         gpt-6.2-sol — NOT the himmel_agent profile default.
         Spends no Claude bank (it spends the OpenAI Codex bank instead).
  hermes (any hermes-driven dev plan, incl. ox-alpha)
      -> CLAUDE CLI reviewer (claude print-mode; opt-in bank spend);
         optionally add a second hermes pass via --route both.
  codex CLI / claude CLI / other lanes
      -> HERMES reviewer, UNLESS the hermes reviewer is itself codex-family
         (HERMES_CRITIC_MODEL / HERMES_CRITIC_FAMILY, or the gpt-6.2-sol
         default itself) — then CLAUDE CLI.

An explicit --route overrides all of that and may knowingly break the
cross-family guarantee (e.g. --route hermes on a hermes-implemented diff).

--model applies to WHICHEVER route runs, and the hermes reviewer's family is
inferred from its resolved model id (gpt-*/o<N>*/codex* => codex, claude-* =>
claude, empty => the profile default, unreachable in practice since the
hermes route always resolves a model — see the default above).
HERMES_CRITIC_FAMILY overrides that inference — use it when --model names a
claude-route model, or when the id does not match these patterns.

Env: CRITIC_ROUTE=claude|hermes|both, HERMES_CRITIC_MODEL=<model>,
     HERMES_CRITIC_FAMILY=<family>.
JSON report on stdout. Exit 0 pass / 1 fail / 2 usage / 3 transport
(fail-open — fall back to another review route).
EOF
}

repo=""
base=""
goal=""
goal_file=""
route="${CRITIC_ROUTE:-}"
hermes_model="${HERMES_CRITIC_MODEL:-}"
model=""
max_pack_bytes=200000

while [ $# -gt 0 ]; do
    case "$1" in
        --repo)      [ $# -ge 2 ] || { usage; exit 2; }; repo="$2"; shift 2 ;;
        --base)      [ $# -ge 2 ] || { usage; exit 2; }; base="$2"; shift 2 ;;
        --goal)      [ $# -ge 2 ] || { usage; exit 2; }; goal="$2"; shift 2 ;;
        --goal-file) [ $# -ge 2 ] || { usage; exit 2; }; goal_file="$2"; shift 2 ;;
        --route)     [ $# -ge 2 ] || { usage; exit 2; }; route="$2"; shift 2 ;;
        --implementer) [ $# -ge 2 ] || { usage; exit 2; }; impl_lane="$2"; shift 2 ;;
        --model)     [ $# -ge 2 ] || { usage; exit 2; }; model="$2"; shift 2 ;;
        --max-pack-bytes) [ $# -ge 2 ] || { usage; exit 2; }; max_pack_bytes="$2"; shift 2 ;;
        -h|--help)   usage; exit 0 ;;
        *) echo "hermes-critic.sh: unknown arg: $1" >&2; usage; exit 2 ;;
    esac
done

if [ -n "$repo" ]; then
    cd "$repo" || { echo "hermes-critic.sh: cannot cd to --repo: $repo" >&2; exit 2; }
fi
git rev-parse --git-dir >/dev/null 2>&1 || { echo "hermes-critic.sh: not a git repo: $(pwd)" >&2; exit 2; }

if [ -n "$goal_file" ]; then
    [ -f "$goal_file" ] || { echo "hermes-critic.sh: goal file not found: $goal_file" >&2; exit 2; }
    goal="$(cat "$goal_file")"
fi
[ -n "$goal" ] || goal="(no task goal provided — review the change on its own merits)"

if [ -z "$model" ] && [ -z "$hermes_model" ]; then
    if command -v node >/dev/null 2>&1 && [ -f "$SCRIPT_DIR/critics.json" ]; then
        hermes_model="$(REG="$SCRIPT_DIR/critics.json" node -e '
          const fs = require("fs");
          try {
            const panel = JSON.parse(fs.readFileSync(process.env.REG, "utf8")).panel || [];
            const row = panel.find(r => r && r.slug === "codex");
            if (row && row.model) process.stdout.write(row.model);
          } catch (e) {}
        ' 2>/dev/null)"
    fi
    [ -n "$hermes_model" ] || hermes_model="gpt-6.2-sol"
fi

hermes_family() {
    if [ -n "${HERMES_CRITIC_FAMILY:-}" ]; then printf '%s' "$HERMES_CRITIC_FAMILY"; return 0; fi
    local id="${model:-$hermes_model}"
    id="${id##*/}"
    case "$id" in
        "")                    printf 'profile-default' ;;
        gpt-*|o[0-9]*|codex*)  printf 'codex' ;;
        claude-*)              printf 'claude' ;;
        *)                     printf 'other' ;;
    esac
}

case "${HERMES_CRITIC_FAMILY:-}" in
    ""|codex|claude|other|profile-default) : ;;
    *) echo "hermes-critic.sh: unknown HERMES_CRITIC_FAMILY '$HERMES_CRITIC_FAMILY' (codex|claude|other|profile-default)" >&2; exit 2 ;;
esac

case "$route" in
    claude|hermes|both) : ;;
    "")
        case "${impl_lane:-}" in
            ""|other) route="hermes" ;;
            hermes)   route="claude" ;;
            codex|claude)
                if [ "$(hermes_family)" != "$impl_lane" ]; then
                    route="hermes"
                elif [ "$impl_lane" = "codex" ]; then
                    route="claude"
                else
                    echo "hermes-critic.sh: --implementer claude with a claude-family hermes reviewer leaves no cross-family route (HERMES_CRITIC_MODEL/HERMES_CRITIC_FAMILY select the reviewer). Point the hermes reviewer at another family, or pass --route explicitly to override the guarantee deliberately." >&2
                    exit 2
                fi ;;
            *) echo "hermes-critic.sh: unknown --implementer '${impl_lane}' (hermes|codex|claude|other)" >&2; exit 2 ;;
        esac
        ;;
    *) echo "hermes-critic.sh: unknown --route '$route' (claude|hermes|both)" >&2; exit 2 ;;
esac

if [ -z "$base" ]; then
    base="$(git merge-base HEAD origin/main 2>/dev/null \
        || git merge-base HEAD origin/master 2>/dev/null \
        || git merge-base HEAD main 2>/dev/null \
        || git merge-base HEAD master 2>/dev/null \
        || echo "")"
fi
[ -n "$base" ] || { echo "hermes-critic.sh: could not resolve a diff base (no origin/main, origin/master, main, or master merge-base — pass --base)" >&2; exit 2; }

diff_text="$(git diff "$base" HEAD)" || { echo "hermes-critic.sh: git diff failed for base $base" >&2; exit 2; }
if [ -z "$diff_text" ]; then
    echo "hermes-critic.sh: empty diff vs $base — nothing to review" >&2
    exit 2
fi

if ! tmp_root="$(cd "${TMPDIR:-/tmp}" && pwd -P)"; then
    echo "hermes-critic.sh: TMPDIR is not a usable directory: ${TMPDIR:-/tmp}" >&2
    exit 2
fi
if ! checkout_root="$(git rev-parse --show-toplevel)" || ! checkout_root="$(cd "$checkout_root" && pwd -P)"; then
    echo "hermes-critic.sh: cannot resolve the reviewed checkout root" >&2
    exit 2
fi
case "$tmp_root/" in
    "$checkout_root"/*) echo "hermes-critic.sh: TMPDIR $tmp_root is inside the reviewed checkout — refusing" >&2; exit 2 ;;
esac
export TMPDIR="$tmp_root"
pack_file="$(mktemp "${TMPDIR:-/tmp}/hermes-critic-pack.XXXXXX")"
trap 'rm -f "$pack_file"' EXIT

{
    printf '%s\n' "You are an independent code-review critic in an Orchestrator-Critic pipeline. The implementation was produced by a different model; review the FINAL code change on its objective merits, like a human PR reviewer. You are seeing only the code — no plans, no chat history."
    printf '%s\n' ""
    printf '%s\n' "Respond with ONLY a JSON object — no markdown fences, no prose before or after — matching exactly this schema:"
    printf '%s\n' '{"passed": boolean, "security_concerns": string[], "logic_errors": string[], "architectural_mismatches": string[], "suggestions": string[], "summary": string}'
    printf '%s\n' "Rules: passed=false if there is ANY security concern or logic error. architectural_mismatches = the change fights the surrounding code's structure or conventions. suggestions = non-blocking improvements."
    printf '%s\n' ""
    printf '%s\n' "## Original task goal"
    printf '%s\n' "$goal"
    printf '%s\n' ""
    printf '%s\n' "## Diff under review ($base..HEAD)"
    printf '%s\n' "$diff_text"
    printf '%s\n' ""
    printf '%s\n' "## Post-change content of touched files (truncated to budget)"
    git diff --name-only "$base" HEAD | while IFS= read -r f; do
        [ -f "$f" ] || continue
        printf '\n===== %s =====\n' "$f"
        cat "$f"
    done
} | head -c "$max_pack_bytes" > "$pack_file"
pack_rc=${PIPESTATUS[0]}
if [ "$pack_rc" -ne 0 ] && [ "$pack_rc" -ne 141 ]; then
    echo "hermes-critic.sh: context-pack assembly failed (rc=$pack_rc)" >&2
    exit 2
fi
if [ "$(wc -c < "$pack_file")" -ge "$max_pack_bytes" ]; then
    printf '\n[CONTEXT PACK TRUNCATED AT %s BYTES — file contents above may end mid-file]\n' "$max_pack_bytes" >> "$pack_file"
fi

err_file="$(mktemp "${TMPDIR:-/tmp}/hermes-critic-err.XXXXXX")"
trap 'rm -f "$pack_file" "$err_file"' EXIT
run_claude_review() {
    local claude_model_args=()
    [ -n "$model" ] && claude_model_args=(--model "$model")
    local out crc scratch_dir bank
    bank="$(CADENCE_USAGE_WORKER=hermes-critic bash "$SCRIPT_DIR/../lib/usage-preflight.sh" 2>/dev/null)"
    if [ "$bank" = "SKIPPED-BANK" ]; then
        echo "hermes-critic.sh: claude route refused — bank preflight returned $bank; fall back to another review route" >&2
        return 1
    fi
    # shellcheck source=../lib/native-auth-pin.sh
    # shellcheck disable=SC1091
    if ! . "$SCRIPT_DIR/../lib/native-auth-pin.sh" ||
       { native_auth_pin_env; [[ -n "${!ANTHROPIC_*}${!anthropic_*}${!CLAUDE_CODE_USE_*}${!claude_code_use_*}" ]]; }; then
        echo "hermes-critic.sh: native-auth pin unavailable — refusing the claude route" >&2
        return 1
    fi
    # shellcheck source=../lib/dedupe-path.sh
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/../lib/dedupe-path.sh"
    local deduped_path
    deduped_path="$(dedupe_path "$PATH")"
    scratch_dir="$(tmpdir)"
    if [ -z "$scratch_dir" ] || [ ! -d "$scratch_dir" ]; then
        echo "hermes-critic.sh: could not create the reviewer scratch cwd — refusing the claude route" >&2
        return 1
    fi
    local critic_settings
    if ! critic_settings="$(bash "$SCRIPT_DIR/../lanes/profile-settings.sh" bare)" || [ -z "$critic_settings" ]; then
        echo "hermes-critic.sh: could not resolve the bare plugin profile — refusing the claude route" >&2
        rm -rf "$scratch_dir"
        return 1
    fi
    # shellcheck source=../lib/claude-lane.sh
    # shellcheck disable=SC1091
    if ! . "$SCRIPT_DIR/../lib/claude-lane.sh" || ! claude_lane_resolve "$SCRIPT_DIR/../.." || ! claude_lane_egress "$(pwd)"; then
        rm -rf "$scratch_dir"
        return 1
    fi
    cd "$scratch_dir" || { rm -rf "$scratch_dir"; return 1; }
    out=""; crc=1
    if [[ -z "${!ANTHROPIC_*}${!anthropic_*}${!CLAUDE_CODE_USE_*}${!claude_code_use_*}" ]]; then
        out="$(PATH="$deduped_path" "${CLAUDE_LANE_CMD[@]}" -p --settings "$critic_settings" --output-format json --permission-mode plan --max-turns 1 --tools "" --strict-mcp-config --mcp-config '{"mcpServers":{}}' ${claude_model_args[@]+"${claude_model_args[@]}"} < "$pack_file" 2>"$err_file")"
        crc=$?
    fi
    [ -n "$scratch_dir" ] && rm -rf "$scratch_dir"
    printf '%s' "$out" | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{try{const j=JSON.parse(d);console.log(j.result??"")}catch(e){console.log(d)}})'
    return $crc
}

run_hermes_review() {
    local m="${model:-$hermes_model}"
    local args=()
    [ -n "$m" ] && args=(--model "$m")
    [ "$(hermes_family)" = "codex" ] && args=(${args[@]+"${args[@]}"} --provider openai-codex)
    local scratch_dir hrc
    scratch_dir="$(tmpdir)"
    if [ -z "$scratch_dir" ] || [ ! -d "$scratch_dir" ]; then
        echo "hermes-critic.sh: could not create the reviewer scratch cwd — refusing the hermes route" >&2
        return 1
    fi
    cd "$scratch_dir" || { rm -rf "$scratch_dir"; return 1; }
    bash "$INVOKE" ${args[@]+"${args[@]}"} --prompt-file "$pack_file" 2>"$err_file"
    hrc=$?
    rm -rf "$scratch_dir"
    return $hrc
}

case "$route" in
    claude)  raw="$(run_claude_review)";  rc=$? ;;
    hermes)  raw="$(run_hermes_review)";  rc=$? ;;
    both)
             raw="$(run_claude_review)"; rc=$?
             if [ $rc -eq 0 ] && [ -n "$raw" ]; then
                 h2="$(run_hermes_review)"; h2_rc=$?
                 if [ "$h2_rc" -ne 0 ] || [ -z "$h2" ]; then
                     echo "hermes-critic.sh: WARN --route both: the hermes second pass failed (rc=$h2_rc): $(cat "$err_file" 2>/dev/null) — reporting the claude verdict alone." >&2
                     h2=""
                 fi
                 if [ -n "$h2" ]; then
                     merge_file="$(mktemp "${TMPDIR:-/tmp}/hermes-critic-h2.XXXXXX")"
                     printf '%s' "$h2" > "$merge_file"
                     raw="$(printf '%s' "$raw" | MERGE_OTHER_FILE="$merge_file" node -e '
let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{
  const grab=(s)=>{try{const m=s.match(/\{[\s\S]*\}/);return m?JSON.parse(m[0]):null}catch(e){return null}};
  const other=(()=>{try{return require("fs").readFileSync(process.env.MERGE_OTHER_FILE,"utf8")}catch(e){return ""}})();
  let a=grab(d), b=grab(other);
  if(!a){console.log(d);return}
  // A parseable object is not yet a verdict: an empty one would merge to the
  // claude result while the summary still advertised a second pass. Require a
  // real verdict — a boolean passed, or one populated finding array.
  const keys=["security_concerns","logic_errors","architectural_mismatches","suggestions"];
  const usable=(o)=>!!o&&(typeof o.passed==="boolean"||keys.some(k=>Array.isArray(o[k])&&o[k].length>0));
  if(!usable(b)){console.error("hermes-critic.sh: WARN --route both: the hermes second pass returned no usable verdict — reporting the claude verdict alone.");console.log(JSON.stringify(a,null,2));return}
  for(const k of keys){
    a[k]=(a[k]||[]).concat(b[k]||[]);
  }
  a.passed=Boolean(a.passed)&&Boolean(b.passed??true);
  a.summary=(a.summary||"")+" | [hermes second pass] "+(b.summary||"");
  console.log(JSON.stringify(a,null,2));
})')"
                     rm -f "$merge_file"
                 fi
             fi
             ;;
esac
if [ "$rc" -ne 0 ] || [ -z "$raw" ]; then
    route_err="$(cat "$err_file" 2>/dev/null)"
    echo "hermes-critic.sh: WARN $route route failed (rc=$rc): ${route_err:-<no stderr>} — fail-open, fall back to another review route and note it in the review summary." >&2
    exit 3
fi

printf '%s' "$raw" | node -e '
let d = "";
process.stdin.on("data", c => d += c).on("end", () => {
    const m = d.match(/\{[\s\S]*\}/);
    // Raw head on EVERY rc=3 path — a malformed-JSON body is the case where it
    // helps most. C0/C1 controls are stripped first: the head is model output,
    // so it can carry ANSI escapes that would rewrite an operator or CI log.
    // The CONTENT is deliberately kept (operator ruling); this is
    // only about the escape sequences.
    const clean = (s) => s.slice(0, 300).replace(/[\x00-\x1F\x7F-\x9F]/g, " ");
    if (!m) { console.error("hermes-critic.sh: no JSON object in critic response. Raw head: " + clean(d)); process.exit(3); }
    let j;
    try { j = JSON.parse(m[0]); }
    catch (e) { console.error("hermes-critic.sh: critic response is not valid JSON: " + e.message + ". Raw head: " + clean(d)); process.exit(3); }
    for (const k of ["security_concerns", "logic_errors", "architectural_mismatches", "suggestions"])
        if (!Array.isArray(j[k])) j[k] = j[k] == null ? [] : [String(j[k])];
    // Fail-closed: findings beat the model self-assessment.
    if ((j.security_concerns.length + j.logic_errors.length) > 0) j.passed = false;
    if (typeof j.passed !== "boolean") j.passed = false;
    console.log(JSON.stringify(j, null, 2));
    process.exit(j.passed ? 0 : 1);
});
'
exit $?
