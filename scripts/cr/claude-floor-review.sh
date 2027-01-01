#!/usr/bin/env bash
# billed-exempt: a /pr-check stage the PR worker runs deliberately; bank-preflight gated
# claude-floor-review.sh — the CONTEXT-FREE Claude floor review.
#
# When CR_REQUIRE_CROSS_MODEL=1 + CR_FLOOR_FALLBACK=claude-only and every
# non-Claude lane is exhausted, clear-review-marker.sh accepts a Claude-only floor
# — but only THIS script's review, never a row the authoring session records
# about its own work. It runs the reviewer in scripts/cr/floor-reviewer.md
# (its body read from that file at runtime, never a paraphrase) in a FRESH headless claude session whose only
# inputs are the diff and a snapshot of every tracked file at the head:
#   - cwd = the snapshot (no .git, so no history, no ledger, no handovers);
#   - --isolated = --safe-mode --strict-mcp-config --no-session-persistence
#     (no CLAUDE.md, auto-memory, skills, plugins, hooks or MCP servers);
#   - --tools Read,Grep,Glob,Write — no Bash, no web, no sub-agents;
#   - no --resume/--continue: a new session every time.
# It then writes <git-common-dir>/cr-floor/<head>.json (head, base, diff hash,
# headless session id, the dispatch id of its registry row, findings — the
# provenance the gate checks), signed with the floor signing key only after
# that registry row reads completed/is_error=false (the trust
# boundary is documented in docs/internals/enforcement.md), and writes
# the findings (verdict empty: the session adjudicates them, gate 4b) plus one
# `avail --model claude-floor --status ok` row recording same-model +
# context-free + the lanes whose exhaustion unlocked it.
#
# WHAT THIS IS NOT: cross-model review. The reviewer is the same model family
# as the author. A fresh context removes the shared CONTEXT (the author's
# reasoning, its brief, its conclusions) but not the shared-model blind spot:
# a class of bug this model does not see, it does not see from a clean start
# either. The gate never counts claude-floor as cross-model evidence.
#
# It refuses to spend (exit 3) unless the operator opted in (the primary's
# ~/.himmel/config.json .policy or the legacy .env sets CR_REQUIRE_CROSS_MODEL truthy AND
# CR_FLOOR_FALLBACK=claude-only) and the ledger shows the floor can actually
# unlock: no non-Claude ok row at this head, and every non-Claude lane that
# recorded a row is exhausted (quota/rate-limit, or a vacuous CodeRabbit pass)
# — or critics.json lists an empty panel and no lane recorded anything — and
# the floor signing key is provisioned (operator, once:
# `node scripts/handover/claude-floor.mjs init-key`).
# An auth/404/config/timeout lane refuses here exactly as it does in the gate.
#
# usage: claude-floor-review.sh --branch <branch> --base <ref> [--head <sha>]
# exit: 0 reviewed + recorded; 2 usage; 3 not eligible (nothing spent);
#       1 the review ran but failed (dispatch refused, is_error, bad output) —
#       recorded as `avail claude-floor unavailable` with a reason;
#       96 a chokepoint seam differs from the session's launch env.
# Env: CR_LEDGER (ledger path, default <git-common-dir>/cr-critic-scores.jsonl;
#      the gate itself reads only the default), HIMMEL_CLAUDE_BIN and the
#      CADENCE_USAGE_* / HIMMEL_REGISTRY_DIR knobs pass through to
#      scripts/lib/claude-headless.sh (tests inject a fake claude there).
set -uo pipefail

case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "claude-floor-review.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/cr/claude-floor-review.sh || exit 96

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
AGENT_MD="$REPO_ROOT/scripts/cr/floor-reviewer.md"

die() { echo "claude-floor-review: $*" >&2; exit "${2:-2}"; }

branch="" base="" head=""
while [ $# -gt 0 ]; do
    case "$1" in
        --branch) [ $# -ge 2 ] || die "--branch needs a value"; branch="$2"; shift 2 ;;
        --base) [ $# -ge 2 ] || die "--base needs a value"; base="$2"; shift 2 ;;
        --head) [ $# -ge 2 ] || die "--head needs a value"; head="$2"; shift 2 ;;
        -h|--help) sed -n '2,40p' "$0"; exit 0 ;;
        *) die "unknown option: $1" ;;
    esac
done
[ -n "$branch" ] || die "--branch is required"
[ -n "$base" ] || die "--base is required"
head=$(git rev-parse --verify "${head:-HEAD}^{commit}" 2>/dev/null) || die "cannot resolve --head"
base=$(git rev-parse --verify "$base^{commit}" 2>/dev/null) || die "cannot resolve --base"
[ "$base" != "$head" ] || die "--base equals --head: there is no diff to review"
# shellcheck source=scripts/lib/review-default-base.sh
. "$REPO_ROOT/scripts/lib/review-default-base.sh" || die "cannot load scripts/lib/review-default-base.sh" 1
default_ref=$(cr_default_base_ref) || die "not eligible: no remote default branch (origin/HEAD or origin/main) to bind --base to. Nothing spent." 3
git merge-base --is-ancestor "$base" "$default_ref" 2>/dev/null ||
    die "not eligible: --base ${base:0:8} is not on the default branch ($default_ref), so the review would cover only part of the branch. Nothing spent." 3
[ -r "$AGENT_MD" ] || die "reviewer agent definition not readable: $AGENT_MD"
git_dir=$(git rev-parse --git-common-dir 2>/dev/null) || die "not in a git repository"
ledger="${CR_LEDGER:-$git_dir/cr-critic-scores.jsonl}"

# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/load-dotenv.sh" || die "cannot load scripts/lib/load-dotenv.sh" 1
if ! declare -F load_policy >/dev/null 2>&1 \
    || ! load_policy --root "$(_load_dotenv_primary_for "$REPO_ROOT")" CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK CR_IMPL_FAMILY_SINCE; then
    die "could not read CR_REQUIRE_CROSS_MODEL/CR_FLOOR_FALLBACK/CR_IMPL_FAMILY_SINCE from ~/.himmel/config.json or .env" 3
fi
norm() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'; }
sf_line=$(bash "$SCRIPT_DIR/../handover/single-family.sh") || sf_line="mode=none family=none"
sf_mode="${sf_line#mode=}"; sf_mode="${sf_mode%% *}"; sf_family="${sf_line##*family=}"
if [ "$sf_mode" = declared ] && [ "$sf_family" != claude ]; then
    die "not eligible: the declared single review family is $sf_family, not claude. Nothing spent." 3
fi
if [ "$sf_mode" = declared ]; then
    unlocked="OK single-family-declared"
else
require_cross=0
case "$(norm "${CR_REQUIRE_CROSS_MODEL:-}")" in
    1|true|on|yes) require_cross=1 ;;
esac
not_asked="not eligible: CR_REQUIRE_CROSS_MODEL is not set, so the gate needs no floor. Nothing spent."
fallback="$(norm "${CR_FLOOR_FALLBACK:-}")"
[ "$require_cross" = 1 ] || { [ "$fallback" = claude-only ] && [ -z "$(norm "${CR_IMPL_FAMILY_SINCE:-}")" ]; } || die "$not_asked" 3
[ "$fallback" = claude-only ] \
    || die "not eligible: CR_FLOOR_FALLBACK is not claude-only, so the gate would refuse a floor row. Nothing spent." 3

# shellcheck disable=SC2016  # JS inside single quotes
unlocked=$(LEDGER="$ledger" FULL_SHA="$head" CRITICS="$SCRIPT_DIR/../handover/critics.json" MF="$REPO_ROOT/scripts/lib/model-family.cjs" \
    BRANCH="$branch" RECORD="$git_dir/cr-impl-family/$branch" REQUIRE="$require_cross" node -e '
  const fs = require("fs"), e = process.env;
  const mf = require(e.MF);
  const rows = (fs.existsSync(e.LEDGER) ? fs.readFileSync(e.LEDGER, "utf8").split("\n") : [])
      .map((l) => { try { return JSON.parse(l); } catch (_) { return null; } }).filter(Boolean);
  const avail = rows.filter((o) => o.kind === "avail" && typeof o.head === "string" && o.head.length >= 7 && e.FULL_SHA.startsWith(o.head));
  if (e.REQUIRE !== "1") {
      const writer = mf.writerReview({ rows, branch: e.BRANCH, head: e.FULL_SHA, recordFile: e.RECORD, avail, requireCross: false });
      if (!writer.applies || !writer.missing.length) { console.log("NOT-ASKED"); process.exit(0); }
  }
  const cross = new Set();
  for (const o of avail) {
      const m = (typeof o.model === "string" ? o.model : "").trim().toLowerCase();
      if (!m || ["claude", "claude-floor", "codex-adv", "coderabbit"].includes(m)) continue;
      const status = String(o.status).trim().toLowerCase();
      if (status === "ok") cross.add(m);
      else if (status === "unavailable" && String(o.reason).trim().toLowerCase() === "record-failed") cross.delete(m);
  }
  if (cross.size) { console.log("NOT-NEEDED a non-Claude critic already responded at this head"); process.exit(0); }
  let empty = false;
  try { const p = JSON.parse(fs.readFileSync(e.CRITICS, "utf8")).panel; empty = Array.isArray(p) && p.length === 0; } catch (_) {}
  const { out, bad } = mf.lanesOut(avail, empty);
  if (bad.length) { console.log("REFUSE lane(s) not exhausted: " + bad.join(" ")); process.exit(0); }
  if (!out.length) { console.log("REFUSE no non-Claude lane recorded a row at this head (silence is not exhaustion)"); process.exit(0); }
  console.log("OK " + out.join(" "));
' 2>/dev/null)
[ "$unlocked" != NOT-ASKED ] || die "$not_asked" 3
fi
case "$unlocked" in
    OK\ *) unlocked="${unlocked#OK }" ;;
    *) echo "claude-floor-review: not eligible at ${head:0:8} — ${unlocked:-could not read the ledger at $ledger}. Nothing spent." >&2; exit 3 ;;
esac
key_err=$(node "$SCRIPT_DIR/../handover/claude-floor.mjs" key-check 2>&1) ||
    die "not eligible: ${key_err#claude-floor: } Nothing spent." 3

# shellcheck source=scripts/lib/prim.sh
. "$SCRIPT_DIR/../lib/prim.sh" || die "cannot source scripts/lib/prim.sh" 1
work=$(tmpdir) || die "tmpdir failed" 1
trap 'rm -rf "$work"' EXIT
snap="$work/snap"
mkdir -p "$snap" || die "mkdir failed" 1
node "$SCRIPT_DIR/../handover/claude-floor.mjs" snapshot "$head" "$snap" || die "snapshot of ${head:0:8} failed" 1
git -c core.abbrev=10 diff --no-color --no-ext-diff "$base...$head" > "$work/diff.patch" || die "git diff failed" 1
[ -s "$work/diff.patch" ] || die "the diff $base...${head:0:8} is empty — nothing to review" 3
diff_hash=$(git hash-object --stdin < "$work/diff.patch") || die "hashing the diff failed" 1
out_json="$snap/.cr-floor-review.json"
rm -f "$out_json" || die "cannot clear $out_json" 1

awk 'NR==1 && $0=="---" {fm=1; next} fm && $0=="---" {fm=0; next} !fm' "$AGENT_MD" > "$work/system.md"
model=$(awk 'NR==1 && $0!="---" {exit} NR>1 && $0=="---" {exit} /^model:/ {sub(/^model:[[:space:]]*/, ""); print; exit}' "$AGENT_MD")
[ -n "$model" ] || die "the reviewer agent frontmatter names no model: — claude-headless.sh requires one" 1
target_out=$(bash "$REPO_ROOT/scripts/lib/prompt-target.sh" check --model "$model" "$AGENT_MD" 2>&1) ||
    die "not eligible: ${target_out:-prompt-target.sh gave no answer} Nothing spent." 3
[ -z "$target_out" ] || echo "claude-floor-review: $target_out" >&2
cat >> "$work/system.md" <<'EOF'

## Floor-review output contract

You are running headless with no conversation history. Your working directory
is a snapshot of the repository at the reviewed commit (read any file you need;
CLAUDE.md files are in it). The diff under review is in the user message.
When done, use the Write tool to create `.cr-floor-review.json` in the working
directory containing ONLY this JSON (no prose, no code fences):
{"findings":[{"severity":"crit|imp|sug","file":"<path>","line":<int or 0>,"text":"<finding + fix>"}]}
Map your groups: Critical -> crit, Important -> imp, Suggestion -> sug.
Zero findings -> {"findings":[]}. Do not modify any other file.
EOF
{
    printf 'Review this diff (%s...%s). It is the ONLY change under review.\n\n' "$base" "$head"
    cat "$work/diff.patch"
} > "$work/prompt.md"

ticket=$(printf '%s' "$branch" | grep -oiE '[a-z][a-z0-9]*-[0-9]+' | head -1 | tr '[:lower:]' '[:upper:]')

record_failure() {
    bash "$SCRIPT_DIR/ledger-append.sh" avail --branch "$branch" --head "$head" --model claude-floor \
        --status unavailable --reason "$1" --detail "$2" >/dev/null 2>&1 || true
    echo "claude-floor-review: the floor review FAILED at ${head:0:8} ($1): $2" >&2
    exit 1
}

# shellcheck source=scripts/lib/claude-lane.sh
. "$REPO_ROOT/scripts/lib/claude-lane.sh" || die "cannot load scripts/lib/claude-lane.sh" 1
claude_lane_egress "$(git rev-parse --show-toplevel)" || die "not eligible: the ${HIMMEL_CLAUDE_LANE:-native} lane may not receive this repo. Nothing spent." 3
bash "$REPO_ROOT/scripts/lib/claude-headless.sh" --role cr-floor --ticket "${ticket:-UNKNOWN-0}" \
    --worktree "$snap" --cwd "$snap" --artifact "$out_json" --permission-mode acceptEdits \
    --prompt-file "$work/prompt.md" --system-prompt-file "$work/system.md" \
    --tools "Read,Grep,Glob,Write" --isolated --max-turns 40 --model "$model" \
    2> "$work/headless.err"
headless_rc=$?
row=$(sed -n 's/^claude-headless\.sh: id=.* registry=//p' "$work/headless.err" | tail -1)
if [ -z "$row" ] || [ ! -r "$row" ]; then
    record_failure "dispatch-refused" "$(grep -v '^load-dotenv: ' "$work/headless.err" | tr '\n' ' ' | tail -c 180)"
fi
IFS=$'\x1f' read -r h_status h_error session_id dispatch_id <<<"$(jq -r '[.status, (.outcome.is_error|tostring), (.outcome.session_id // ""), .id] | join("\u001f")' "$row" 2>/dev/null)"
[ "$h_error" = "false" ] || record_failure "empty-response" "headless envelope is_error=$h_error (rc=$headless_rc)"
if [ "$h_status" != "completed" ] || [ "$headless_rc" -ne 0 ]; then
    record_failure "empty-response" "dispatch status=$h_status rc=$headless_rc: no review artifact"
fi
[ -n "$session_id" ] || record_failure "malformed-output" "headless envelope carries no session_id"

# shellcheck disable=SC2016  # JS inside single quotes
findings=$(OUT="$out_json" node -e '
  try {
      const f = JSON.parse(require("fs").readFileSync(process.env.OUT, "utf8")).findings;
      if (!Array.isArray(f)) throw 0;
      for (const x of f) {
          if (!["crit", "imp", "sug"].includes(x.severity) || typeof x.file !== "string" || typeof x.text !== "string" || x.text.trim() === "") throw 0;
          if (!(Number.isInteger(x.line) && x.line >= 0)) throw 0;
      }
      console.log(JSON.stringify(f));
  } catch (_) { process.exit(1); }' 2>/dev/null) || record_failure "malformed-output" "the reviewer did not write a valid .cr-floor-review.json"

n=$(printf '%s' "$findings" | jq 'length')
if [ "$n" -gt 0 ]; then
    printf '%s' "$findings" | jq -c --arg b "$branch" --arg h "$head" \
        'to_entries[] | {branch:$b, head:$h, model:"claude-floor", id:("claude-floor-" + ((.key + 1)|tostring)),
                         severity:.value.severity, file:.value.file, line:.value.line, verdict:"", text:.value.text}' \
        > "$work/batch.jsonl"
    bash "$SCRIPT_DIR/ledger-append.sh" finding --batch-file "$work/batch.jsonl" >/dev/null \
        || die "recording the floor findings failed" 1
fi
bash "$SCRIPT_DIR/ledger-append.sh" avail --branch "$branch" --head "$head" --model claude-floor --status ok \
    --detail "same-model context-free session=$session_id unlocked_by=$unlocked" >/dev/null \
    || die "recording the floor avail row failed" 1

mkdir -p "$git_dir/cr-floor" || die "cannot create $git_dir/cr-floor" 1
if ! jq -n --arg head "$head" --arg base "$base" --arg diff_hash "$diff_hash" --arg session_id "$session_id" \
    --arg dispatch_id "$dispatch_id" --arg unlocked "$unlocked" --argjson findings "$findings" \
    '{schema:2, head:$head, base:$base, diff_hash:$diff_hash, session_id:$session_id, dispatch_id:$dispatch_id,
      model:"claude-floor", family:"claude", reviewer:"scripts/cr/floor-reviewer.md", same_model:true, context_free:true,
      unlocked_by:($unlocked | split(" ")), findings:$findings}' > "$work/artifact.json" \
    || ! node "$SCRIPT_DIR/../handover/claude-floor.mjs" sign "$work/artifact.json" "$row" >"$git_dir/cr-floor/$head.json.tmp" \
    || ! mv "$git_dir/cr-floor/$head.json.tmp" "$git_dir/cr-floor/$head.json"; then
    die "cannot write the floor artifact" 1
fi

echo "claude-floor-review: reviewed ${head:0:8} ($n finding(s), session $session_id). Unlocked by: $unlocked."
echo "  COVERED: scripts/cr/floor-reviewer.md in a fresh headless claude session over the diff + a snapshot of this head only (no session context)."
echo "  NOT COVERED: cross-model review. Same model family as the author — the shared-model blind spot remains."
[ "$n" -eq 0 ] || echo "  Adjudicate the claude-floor-N findings (ledger-append.sh finding ... --verdict) before clearing."
