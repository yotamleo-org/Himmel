#!/usr/bin/env bash
# file-deferred-issues — check that low-severity CR text findings are in the CR ledger.
#
# It files nothing and prints no finding text, in any tracker mode: no ticket,
# issue, comment or PR-body list.
#
# Input (--input file, or `-` for stdin): lines tagged NIT, LOW, SUGGESTION,
# IMPROVEMENT or DEFERRED in the shape
#     path/to/file.ext:LINE: <SEVERITY>: <problem>. <fix>.
# (bullets and backticks are stripped), and the critic panel's
# `## Suggestions (N found)` + `- [id]: text [path:line]` items. Important and
# Critical items are not read: they block through the ledger already.
#
#   --import   record each unique finding the ledger does not hold yet as a row
#              (model review-toolkit, id from the file anchor and claim).
#   default    every finding must match a ledger identity on the branch whose
#              verdict is fixed, disproved or deferred.
#
# Exit codes:
#     0 — completed
#     1 — usage / input error
#     2 — required tool missing or environment unusable, the tracker setting is
#         invalid (e.g. TRACKER=jira without JIRA_PROJECT_KEY) or the forge
#         could not be detected
#     3 — --import could not write a ledger row
#     4 — at least one finding has no ledger row with a final verdict
set -euo pipefail

PR_NUMBER=""
INPUT=""
IMPORT=0
DRY_RUN=0
BRANCH=""
HEAD_SHA=""

usage() {
    cat <<'EOF'
Usage: file-deferred-issues.sh --pr <number> --input <file|-> [--branch <name>]
       file-deferred-issues.sh --import --input <file|-> [--branch <name>] [--head <sha>]

Required:
  --input <file|->   Review output to scan. `-` reads from stdin.
  --pr <number>      Target PR number (not needed with --import).

Optional:
  --import           Record the findings as ledger rows (/pr-check step 4.5).
  --branch <name>    Branch of the ledger rows (default: the current branch).
  --head <sha>       Head an imported row is recorded at (default: HEAD).
  --dry-run          Same as the default check, which writes nothing.

Nothing is ever filed and no finding text is printed.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --pr)      PR_NUMBER="${2:-}"; shift 2 ;;
        --input)   INPUT="${2:-}"; shift 2 ;;
        --import)  IMPORT=1; shift ;;
        --branch)  BRANCH="${2:-}"; shift 2 ;;
        --head)    HEAD_SHA="${2:-}"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --label|--residual-of|--fu-class|--fu-why|--fu-override|--class) shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *)         echo "ERR file-deferred-issues: unknown arg: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [ "$IMPORT" -eq 1 ] && [ "$DRY_RUN" -eq 1 ]; then
    echo "ERR file-deferred-issues: --import writes rows; it takes no --dry-run" >&2
    exit 1
fi
if [ -z "$INPUT" ] || { [ "$IMPORT" -eq 0 ] && [ -z "$PR_NUMBER" ]; }; then
    echo "ERR file-deferred-issues: --input is required, and --pr too without --import" >&2
    usage >&2
    exit 1
fi
if [ -n "$PR_NUMBER" ] && ! [[ "$PR_NUMBER" =~ ^[0-9]+$ ]]; then
    echo "ERR file-deferred-issues: --pr must be a positive integer, got: $PR_NUMBER" >&2
    exit 1
fi

FDI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FDI_LIB_DIR="$FDI_DIR/../lib"
# shellcheck source=scripts/lib/project-mode.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$FDI_LIB_DIR/project-mode.sh"
# shellcheck source=scripts/lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$FDI_LIB_DIR/load-dotenv.sh"
load_dotenv JIRA_PROJECT_KEY >/dev/null 2>&1 || true
if ! PM_TRACKER=$(project_mode_tracker); then
    echo "ERR file-deferred-issues: invalid tracker setting (see above)." >&2
    exit 2
fi
tracker_explicit="${TRACKER:-$(git config --get himmel.tracker 2>/dev/null || true)}"
if [ "$PM_TRACKER" = jira ]; then
    TRACKER_MODE=jira
elif [ -n "$tracker_explicit" ]; then
    TRACKER_MODE=none
else
    if ! PM_FORGE=$(project_mode_forge --quiet); then
        echo "ERR file-deferred-issues: invalid forge setting (see above)." >&2
        exit 2
    fi
    case "$PM_FORGE" in
        github|bitbucket) TRACKER_MODE=forge ;;
        *)                TRACKER_MODE=none ;;
    esac
fi
echo "tracker=${TRACKER_MODE}"

for tool in git node; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "ERR file-deferred-issues: required tool '$tool' not on PATH" >&2
        exit 2
    fi
done

if [ "$INPUT" = "-" ]; then
    INPUT_CONTENT=$(cat)
elif [ -f "$INPUT" ] && [ -r "$INPUT" ]; then
    INPUT_CONTENT=$(cat "$INPUT")
else
    echo "ERR file-deferred-issues: --input file not readable: $INPUT" >&2
    exit 1
fi
if [ -z "$INPUT_CONTENT" ]; then
    echo "ERR file-deferred-issues: input is empty" >&2
    exit 1
fi

[ -n "$BRANCH" ] || BRANCH=$(git symbolic-ref --short -q HEAD || true)
[ -n "$HEAD_SHA" ] || HEAD_SHA=$(git rev-parse HEAD)
if [ -z "$BRANCH" ]; then
    echo "ERR file-deferred-issues: a detached HEAD names no branch; pass --branch" >&2
    exit 1
fi
LEDGER="${CR_LEDGER:-$(git rev-parse --git-common-dir)/cr-critic-scores.jsonl}"

# shellcheck disable=SC2016
printf '%s\n' "$INPUT_CONTENT" | FDI_DIR="$FDI_DIR" CR_LEDGER="$LEDGER" BRANCH="$BRANCH" HEAD_SHA="$HEAD_SHA" IMPORT="$IMPORT" node -e '
const fs = require("fs"), cp = require("child_process"), crypto = require("crypto"), path = require("path"), e = process.env;
const { normalizeFileAnchor, normalizeClaim } = require(path.join(e.FDI_DIR, "finding-fingerprint.js"));
const auth = require(path.join(e.FDI_DIR, "ledger-amend-auth.js"));

const claimOf = (t) => normalizeClaim(t.replace(/\s*\[(?:prefilter-demoted|pre-existing|context)\]/g, ""));
const items = new Map();
const add = (file, line, text) => {
  const anchor = normalizeFileAnchor(file), claim = claimOf(text);
  const id = "rt-" + crypto.createHash("sha1").update(anchor + "\u001f" + claim).digest("hex").slice(0, 12);
  if (!items.has(id)) items.set(id, { id, file, line, text, anchor, claim });
};
let section = "";
for (const raw of fs.readFileSync(0, "utf8").split(/\r?\n/)) {
  const head = /^##\s+(.+)\s+\([0-9]+\s+found\)\s*$/.exec(raw);
  if (head) { section = head[1]; continue; }
  if (/^##\s/.test(raw)) { section = ""; continue; }
  const panel = /^\s*(?:[-*]\s+)?\[([^\]]+)\]:\s*(.*)$/.exec(raw);
  if (panel) {
    if (section !== "Suggestions") continue;
    const loc = /\S\s+\[([^\]\[\s]+?)(?::([0-9]+))?\]\s*$/.exec(panel[2]);
    add(loc ? loc[1] : "", loc && loc[2] ? loc[2] : "", "- [" + panel[1] + "]: " + panel[2]);
    continue;
  }
  const line = raw.replace(/^\s*[-*]\s+/, "").replace(/^`+/, "").replace(/`+$/, "");
  const m = /^([^\s:`]+)`*(?::([0-9]+))?[\s`]*:[\s`]*(?:NIT|LOW|SUGGESTION|IMPROVEMENT|DEFERRED)[\s`]*:\s*(.*)$/.exec(line);
  if (m) add(m[1], m[2] || "", m[3]);
}

let text = "";
try { text = fs.readFileSync(e.CR_LEDGER, "utf8"); } catch (_) { text = ""; }
const rows = [];
for (const l of text.split("\n")) { try { const r = JSON.parse(l); if (r && typeof r === "object") rows.push(r); } catch (_) {} }
const kept = new Set(auth.filterRows(rows));
const key = (branch, head, r) => [branch, head, r.finding_id, r.artifact || "diff", r.perspective || "off"].join("\u001f");
const amends = new Map();
for (const a of rows) {
  if (a.kind !== "amend" || !a.set || !kept.has(a)) continue;
  const k = key(a.branch || "", a.target_head, a);
  amends.set(k, Object.assign({}, amends.get(k), a.set));
}
const findings = rows
  .filter((r) => r.kind === "finding" && ((r.branch || "") === "" || r.branch === e.BRANCH))
  .map((r) => Object.assign({}, r, amends.get(key("", r.head, r)), r.branch ? amends.get(key(r.branch, r.head, r)) : {}));
const matches = (item, r) => {
  if (normalizeFileAnchor(r.file) !== item.anchor) return false;
  if (!r.text) return false;
  if (r.text.length < 500) return claimOf(r.text) === item.claim;
  return item.claim.startsWith(claimOf(r.text).replace(/\s*\[[^\]]*$/, ""));
};
const where = (i) => (i.file ? i.file + (i.line ? ":" + i.line : "") : "(no file)");
const held = (i) => findings.filter((r) => matches(i, r)).pop();

if (e.IMPORT === "1") {
  let added = 0, failed = 0;
  for (const i of items.values()) {
    if (held(i)) continue;
    const p = cp.spawnSync("bash", [path.join(e.FDI_DIR, "ledger-append.sh"), "finding", "--branch", e.BRANCH, "--head", e.HEAD_SHA,
      "--model", "review-toolkit", "--id", i.id, "--severity", "sug", "--file", i.file, "--line", i.line, "--text", i.text], { stdio: "ignore" });
    if (p.status === 0) added++;
    else { failed++; console.error("unrecorded " + where(i) + " " + i.id); }
  }
  console.log("review findings imported into the ledger: " + added + " new, " + (items.size - added - failed) + " already recorded");
  process.exitCode = failed ? 3 : 0;
} else {
  const open = [...items.values()].filter((i) => !["fixed", "disproved", "deferred"].includes((held(i) || {}).verdict));
  if (open.length) {
    for (const i of open) console.error("unmatched " + where(i) + " " + i.id);
    console.error("file-deferred-issues: " + open.length + " of " + items.size + " review findings have no ledger row with a final verdict; run --import (step 4.5) and record a verdict");
    process.exitCode = 4;
  } else {
    console.log("review findings are dispositioned in the ledger: " + items.size + " lines, nothing filed");
  }
}
'
