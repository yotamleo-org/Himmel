#!/usr/bin/env bash
# shellcheck disable=SC2016  # single quotes in node -e intentional (shell vars arrive via env)
# scripts/cr/known-findings.sh — known-findings self-review
# Deterministic (no LLM) pre-panel check: matches a diff against the recurring
# CR finding classes in scripts/cr/known-findings.json and emits a checklist the
# session fixes or pre-rebuts BEFORE /pr-check step 3 spends a critic round.
# Also the source of the critic-prompt "already adjudicated" block and the
# lean-invoke refresh (re-mine the CR ledger + re-import a CodeRabbit
# learnings export). READ-ONLY except --refresh, which rewrites ONLY the
# `evidence` fields, `refreshed_at`, and the top-level `learnings_export` summary
# (rows / total uses / unmatched count) of the JSON.
#
# Usage:
#   known-findings.sh --diff [<range>] [--json] checklist for `git diff <range>` (default <default-branch>...HEAD)
#   known-findings.sh --diff [<range>] --area   same, with a state per hit (open|waived|checked, from the latest
#                                               preflight row for this branch), then a "preflight: classes hit N · fixed F ·
#                                               waived W · checked C" line; exit 3 while any hit is open
#   known-findings.sh --diff [<range>] --area --branch <b> --head <sha>   same, reading the ledger state of
#                                               branch <b> at head <sha> (7-40 hex) instead of the station's
#                                               own branch and HEAD: the no-checkout review of an outside PR; both optional
#   known-findings.sh --prompt                  critic-prompt block (prompt:true classes)
#   known-findings.sh --list                    markdown table (human index)
#   known-findings.sh --ladder                  class count per rung (design|gate|advisory|prompt|human),
#                                               then the promotion queue: prompt/advisory classes with
#                                               real ledger recurrences (agreed, confirmed or fixed), most
#                                               first, then PROMOTION PROPOSALS: PROPOSE lines for classes
#                                               whose real recurrences since the rung was set reach N across M branches
#   known-findings.sh --refresh [--learnings <export.csv>]   (also prints the promotion proposals; with
#                                               --learnings also the feed: STALE / DEFERRED / STATUS-UNKNOWN /
#                                               DUPLICATE / PROMOTE-HINT / PROPOSE-CLASS lines and a
#                                               learnings_export rows/live_rows/stale_rows/unmatched_rows line)
#   Proposal thresholds (--ladder, --refresh): --min-recurrences N, --min-branches M. Defaults: 3 and 2
#   for a move to prompt or advisory; 10 and 5, counting only the last 30 days, for a move to the gate rung.
#   A class counts real findings (verdict agreed, confirmed or fixed) dated at/after its optional `rung_since`
#   (YYYY-MM-DD; absent = the whole ledger). A finding is attributed to a class only when its file hits the
#   class `globs` AND its ledger `text` hits the class `match` (a JS regex, case-insensitive); a class with
#   no `match` is skipped. A class with `platform: "windows"` is never proposed. A `rebuttal` class is never
#   proposed above prompt: when at least 80 percent of its adjudicated findings were disproved and none was
#   real in the last 30 days it gets `PROPOSE [id] retire` instead. The target is one rung up
#   (human->prompt, prompt->advisory, advisory->gate) with a hosting suggestion. Proposals are printed
#   only; no rung, gate, hook or setting is ever changed.
# Env: KNOWN_FINDINGS_PROMOTE_N / KNOWN_FINDINGS_PROMOTE_M (defaults for the flags above),
#      KNOWN_FINDINGS_FILE (default: <this dir>/known-findings.json; --refresh instead defaults to the current git tree's scripts/cr/known-findings.json and exits 2 when it has none),
#      CR_LEDGER (default: $(git rev-parse --git-common-dir)/cr-critic-scores.jsonl)
# Exit: 0 (advisory — a match is NOT a failure), 2 usage / missing input / unknown detector type, 3 (--diff --area only) an open hit.
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/anchor-handoff.sh" || exit 2

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
KF="${KNOWN_FINDINGS_FILE:-$SCRIPT_DIR/known-findings.json}"
MODE="" RANGE="" JSON=0 AREA=0 LEARNINGS="" OPT_BRANCH="" OPT_HEAD=""
PROMO_N="${KNOWN_FINDINGS_PROMOTE_N:-}" PROMO_M="${KNOWN_FINDINGS_PROMOTE_M:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --diff)      MODE="diff"
                 if [ $# -ge 2 ] && [ "${2#-}" = "$2" ]; then RANGE="$2"; shift 2; else RANGE=""; shift; fi;;
    --prompt)    MODE=prompt; shift;;
    --list)      MODE=list; shift;;
    --classify)  MODE=classify; shift;;
    --ladder)    MODE=ladder; shift;;
    --refresh)   MODE=refresh; shift;;
    --learnings) [ $# -ge 2 ] || { echo "known-findings.sh: --learnings requires a csv path" >&2; exit 2; }; LEARNINGS="$2"; shift 2;;
    --min-recurrences) [ $# -ge 2 ] || { echo "known-findings.sh: --min-recurrences requires a number" >&2; exit 2; }; PROMO_N="$2"; shift 2;;
    --min-branches)    [ $# -ge 2 ] || { echo "known-findings.sh: --min-branches requires a number" >&2; exit 2; }; PROMO_M="$2"; shift 2;;
    --json)      JSON=1; shift;;
    --area)      AREA=1; shift;;
    --branch)    [ $# -ge 2 ] || { echo "known-findings.sh: --branch requires a branch name" >&2; exit 2; }; OPT_BRANCH="$2"; shift 2;;
    --head)      [ $# -ge 2 ] || { echo "known-findings.sh: --head requires a commit sha" >&2; exit 2; }; OPT_HEAD="$2"; shift 2;;
    -h|--help)   sed -n '2,30p' "$0"; exit 0;;
    *) echo "known-findings.sh: unknown option $1" >&2; exit 2;;
  esac
done
[ -n "$MODE" ] || { echo "known-findings.sh: one of --diff <range> | --prompt | --list | --classify | --ladder | --refresh is required" >&2; exit 2; }
case "$PROMO_N" in *[!0-9]*) echo "known-findings.sh: promotion N must be a non-negative integer (got '$PROMO_N')" >&2; exit 2;; esac
case "$PROMO_M" in *[!0-9]*) echo "known-findings.sh: promotion M must be a non-negative integer (got '$PROMO_M')" >&2; exit 2;; esac
[ -z "$OPT_BRANCH$OPT_HEAD" ] || [ "$AREA" = 1 ] || { echo "known-findings.sh: --branch and --head are valid only with --diff --area" >&2; exit 2; }
case "$OPT_BRANCH" in -*|*[[:space:][:cntrl:]]*) echo "known-findings.sh: --branch must not start with '-' or hold whitespace or control characters (got '$OPT_BRANCH')" >&2; exit 2;; esac
case "$OPT_HEAD" in *[!0-9a-f]*) echo "known-findings.sh: --head must be 7 to 40 lowercase hex characters (got '$OPT_HEAD')" >&2; exit 2;; esac
[ -z "$OPT_HEAD" ] || [ "${#OPT_HEAD}" -ge 7 ] && [ "${#OPT_HEAD}" -le 40 ] || { echo "known-findings.sh: --head must be 7 to 40 lowercase hex characters (got '$OPT_HEAD')" >&2; exit 2; }
[ "$AREA" = 0 ] || [ "$MODE" = diff ] || { echo "known-findings.sh: --area is valid only with --diff" >&2; exit 2; }
if [ "$MODE" = refresh ] && [ -z "${KNOWN_FINDINGS_FILE:-}" ]; then
  _kf_top="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git rev-parse --show-toplevel 2>/dev/null)" || _kf_top=""  # swallow-ok: no git tree is reported just below
  KF="$_kf_top/scripts/cr/known-findings.json"
  [ -n "$_kf_top" ] && [ -f "$KF" ] || { echo "known-findings.sh: --refresh needs scripts/cr/known-findings.json in the current git tree (or KNOWN_FINDINGS_FILE)" >&2; exit 2; }
fi
[ -f "$KF" ] || { echo "known-findings.sh: not found: $KF" >&2; exit 2; }
command -v node >/dev/null 2>&1 || { echo "known-findings.sh: node is required" >&2; exit 2; }

DIFF_FILE=""
if [ "$MODE" = diff ]; then
  if [ -z "$RANGE" ]; then
    # shellcheck disable=SC1091  # sourced for default_branch only; resolved relative to this script
    _db="$(. "$SCRIPT_DIR/../guardrails/lib.sh" 2>/dev/null && default_branch 2>/dev/null)" || _db=""
    RANGE="${_db:-main}...HEAD"
  fi
  DIFF_FILE="$(mktemp "${TMPDIR:-/tmp}/known-findings.XXXXXX")" || { echo "known-findings.sh: mktemp failed" >&2; exit 2; }
  trap 'rm -f "$DIFF_FILE"' EXIT
  if ! git diff -U0 -M --no-color "$RANGE" > "$DIFF_FILE" 2>/dev/null; then
    echo "known-findings.sh: git diff $RANGE failed" >&2; exit 2
  fi
fi
LEDGER="${CR_LEDGER:-$(git rev-parse --git-common-dir 2>/dev/null)/cr-critic-scores.jsonl}"
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
BRANCH=""; HEADSHA=""
if [ "$AREA" = 1 ]; then
  BRANCH="$OPT_BRANCH"; HEADSHA="$OPT_HEAD"
  [ -n "$BRANCH" ] || BRANCH="$(git rev-parse --abbrev-ref HEAD)" || { echo "known-findings.sh: cannot resolve the current branch" >&2; exit 2; }
  [ -n "$HEADSHA" ] || HEADSHA="$(git rev-parse HEAD)" || { echo "known-findings.sh: cannot resolve HEAD" >&2; exit 2; }
fi
if [ "$MODE" = refresh ] && [ -n "$LEARNINGS" ] && [ ! -f "$LEARNINGS" ]; then
  echo "known-findings.sh: learnings export not found: $LEARNINGS" >&2; exit 2
fi

SCRIPT_DIR="$SCRIPT_DIR" MODE="$MODE" KF="$KF" AREA="$AREA" BRANCH="$BRANCH" HEADSHA="$HEADSHA" JSON="$JSON" DIFF_FILE="$DIFF_FILE" RANGE="$RANGE" LEDGER="$LEDGER" PROMO_N="$PROMO_N" PROMO_M="$PROMO_M" LEARNINGS="$LEARNINGS" REPO_ROOT="$REPO_ROOT" node -e '
const fs = require("fs"), path = require("path");
const T0 = Date.now();
const MODE = process.env.MODE, KF = process.env.KF, JSON_OUT = process.env.JSON === "1";
const ROOT = process.env.REPO_ROOT;
const db = JSON.parse(fs.readFileSync(KF, "utf8"));
const classes = db.classes || [];

// The learnings feed for /cr-learnings-refresh: STALE / DEFERRED / STATUS-UNKNOWN per row, DUPLICATE groups,
// PROMOTE-HINT and PROPOSE-CLASS clusters over the live unmatched rows. Printed only; nothing is deleted or edited.
const STOP = new Set("the and for with that this when are not but you use its from into any all can has have been will should must only also than then them they their there which what each such via per".split(" "));
const toks = (t) => (String(t).toLowerCase().match(/[a-z0-9_]{3,}/g) || []).filter((w) => !STOP.has(w));
const ticketStatus = (() => { // key -> status string, or null when unknown; a TSV (key<TAB>status) is injectable so tests stay offline
  const cache = {}; let tsv = null;
  const inj = process.env.KNOWN_FINDINGS_TICKET_STATUS;
  if (inj !== undefined) { tsv = {}; try { for (const l of fs.readFileSync(inj, "utf8").split("\n")) { const [k, s] = l.split("\t"); if (k && s) tsv[k.trim()] = s.trim(); } } catch (e) { tsv = {}; } }
  return (key) => { if (tsv) return tsv[key] || null; if (key in cache) return cache[key];
    let st = null;
    try { const cp = require("child_process");
      const common = cp.execFileSync("git", ["rev-parse", "--path-format=absolute", "--git-common-dir"], { cwd: ROOT, encoding: "utf8" }).trim();
      const out = cp.execFileSync("node", [path.join(path.dirname(common), "scripts/jira/dist/index.js"), "get", key], { encoding: "utf8", timeout: 15000, env: Object.assign({ JIRA_PROJECT_KEY: "HIMMEL" }, process.env), stdio: ["ignore", "pipe", "ignore"] });
      st = (out.split("\n")[0].split("\t")[2] || "").trim() || null; } catch (e) { st = null; }
    return (cache[key] = st); };
})();
const isClosed = (s) => /^(done|closed|resolved|won.?t do|cancel+ed|rejected)/i.test(s);
function learningsFeed(rows) {
  let tracked = null;
  try { tracked = new Set(require("child_process").execFileSync("git", ["ls-files"], { cwd: ROOT, encoding: "utf8", maxBuffer: 1 << 28 }).split("\n").filter(Boolean)); } catch (e) { tracked = null; }
  let repoFull = ""; // a row is judged against this checkout only when its repository is known and is this one
  try { repoFull = require("child_process").execFileSync("git", ["remote", "get-url", "origin"], { cwd: ROOT, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim().replace(/\.git$/, "").split(/[/:]/).slice(-2).join("/").toLowerCase(); } catch (e) { repoFull = ""; }
  const sameRepo = (repo) => { const r = repo.toLowerCase(); return !!repoFull && !!r && (r.includes("/") ? r === repoFull : r === repoFull.split("/").pop()); };
  const lines = [], stale = [], live = [], short = (t) => t.slice(0, 80);
  // every reason except the platform one, first hit wins; a file under the renamed console-kit dir is looked up as chief-kit
  const otherReason = (r) => {
    if (/\bglm\b/i.test(r.text)) return "glm";
    if (/propagat\w*[^.]*\bprivate\b|\bprivate\b[^.]*propagat/i.test(r.text)) return "private-repo-propagation";
    const file = r.file.replace(/^\.?\//, "");
    if (tracked && tracked.size && r.file && sameRepo(r.repo) && !/[*?\[]/.test(r.file) && !tracked.has(file) && !tracked.has(file.replace(/(^|\/)console-kit\//, "$1chief-kit/"))) return "file-gone";
    return null;
  };
  // a rule that rejects the platform ("not <os>", "<os> support dropped") states current policy, not a claim about it
  const rejectsPlatform = /\b(?:not|no|never|without)\s+(?:\w+\s+){0,3}windows\b|\bwindows\b[^.;]{0,60}\b(?:dropped|unsupported|not supported|no longer|removed|retired)\b/i;
  for (const r of rows) {
    let reason = null;
    if (/\bwindows\b|\.ps1\b|powershell|\bpwsh\b|git.?bash|\bmsys2?\b|cygwin/i.test(r.text)) reason = "windows";
    else reason = otherReason(r);
    if (reason === "windows" && rejectsPlatform.test(r.text)) reason = otherReason(r);
    const key = (r.text.match(/\bHIMMEL-\d+\b/) || [])[0];
    if (!reason && key && /defer|follow.?up|tracked|until|pending|revisit/i.test(r.text)) {
      const st = ticketStatus(key);
      if (st === null) lines.push(`STATUS-UNKNOWN row=${r.n} ticket=${key} (Jira status unreachable; not STALE)`);
      else if (isClosed(st)) reason = `closed-deferral ${key} (${st})`;
      else lines.push(`DEFERRED row=${r.n} uses=${r.uses} ticket=${key} status=${st} ${r.file} ${short(r.text)}`);
    }
    if (reason) { stale.push(r); lines.push(`STALE row=${r.n} uses=${r.uses} reason=${reason} ${r.file} ${short(r.text)}`); } else live.push(r);
  }
  // duplicates: same file + normalized 12-token rule head
  const groups = {};
  for (const r of live) { const h = toks(r.text).slice(0, 12).join(" "), k = r.repo.toLowerCase() + "\u0000" + r.file + "\u0000" + h; if (h) (groups[k] = groups[k] || []).push(r); }
  const dupGroups = Object.values(groups).filter((g) => g.length > 1);
  for (const g of dupGroups) lines.push(`DUPLICATE rows=${g.map((r) => r.n).join(",")} uses=${g.reduce((s, r) => s + r.uses, 0)} ${g[0].file} ${short(g[0].text)}`);
  const dupOf = new Map(); for (const g of dupGroups) for (const r of g) dupOf.set(r.n, g.length);
  // promotion hint: a live unmatched row with 100+ uses or 3+ near-duplicates
  const um = live.filter((r) => !r.hit);
  for (const r of um) { const d = dupOf.get(r.n) || 1; if (r.uses >= 100 || d >= 3) lines.push(`PROMOTE-HINT row=${r.n} uses=${r.uses} near-duplicates=${d} ${r.file} ${short(r.text)}`); }
  // clusters of live unmatched rows: same file area (first two dirs) + a shared rule 3-gram; 2+ rows or 25+ uses
  const area = (f) => f.split("/").slice(0, -1).slice(0, 2).join("/") || ".";
  const idx = {};
  for (const r of um) { const t = toks(r.text); for (let i = 0; i + 3 <= t.length; i++) { const k = r.repo.toLowerCase() + "\u0000" + area(r.file) + "\u0000" + t.slice(i, i + 3).join(" "); (idx[k] = idx[k] || []); if (!idx[k].includes(r)) idx[k].push(r); } }
  const taken = new Set(), clusters = [];
  for (const [k, rs] of Object.entries(idx).sort((a, b) => b[1].length - a[1].length || (a[0] < b[0] ? -1 : 1))) {
    const free = rs.filter((r) => !taken.has(r.n)); if (free.length < 2) continue;
    free.forEach((r) => taken.add(r.n)); clusters.push({ area: k.split("\u0000")[1], gram: k.split("\u0000")[2], rows: free }); }
  for (const r of um) if (!taken.has(r.n) && r.uses >= 25) { taken.add(r.n); clusters.push({ area: area(r.file), gram: toks(r.text).slice(0, 3).join(" "), rows: [r] }); }
  const usedIds = new Set();
  for (const c of clusters) {
    if (!c.gram) continue; // a row of only stop words has no phrase to match, so the class could never attribute anything
    const uses = c.rows.reduce((s, r) => s + r.uses, 0);
    let id = c.gram.replace(/ /g, "-").replace(/[^a-z0-9_-]/g, "") || "cluster";
    if (usedIds.has(id)) id += "-" + (c.area.replace(/[^a-z0-9]+/gi, "-").replace(/^-|-$/g, "").toLowerCase() || "root");
    for (let n = 2; usedIds.has(id); n++) id = id.replace(/-\d+$/, "") + "-" + n;
    usedIds.add(id);
    const kind = c.rows.some((r) => /false positive|by design|intentional|not a bug|do not flag|should not (be )?flag/i.test(r.text)) ? "rebuttal" : "fix";
    const match = c.gram.replace(/ /g, "[\\s\\S]{1,120}?");
    const verified = c.rows.every((r) => new RegExp(match, "i").test(r.text)) ? "" : " match-check=failed";
    lines.push(`PROPOSE-CLASS id=${id} rows=${c.rows.length} uses=${uses} globs=${c.area === "." ? "*" : c.area + "/**"} match=${match} kind=${kind} canonical=${short(c.rows[0].text)} (rows ${c.rows.map((r) => r.n).join(",")})${verified}`); }
  return { lines, stale, live };
}
// `rung` is the top rung of the correction ladder the class has
// reached (see the `_schema` note). A class without a valid one is a schema
// error, never a silent miss in the --ladder count. Checked in the catalogue-
// maintenance modes only: --diff and --prompt sit on the critic hot path, where
// a schema error would silently drop the checklist / prompt block.
const RUNGS = ["design", "gate", "advisory", "prompt", "human"];
const badRung = ["list", "ladder", "refresh"].includes(MODE) ? classes.filter(c => !RUNGS.includes(c.rung)) : [];
if (badRung.length) {
  console.error(`known-findings.sh: schema: ${badRung.length} class(es) without a valid rung (${RUNGS.join("|")}): ${badRung.map(c => `${c.id}=${JSON.stringify(c.rung ?? null)}`).join(", ")}`);
  process.exit(2);
}

// glob → RegExp: ** = any path, * = one segment, ? = one char. Placeholders
// first, so the "*" pass cannot rewrite the ".*" the "**" pass just emitted.
const globRe = (g) => new RegExp("^" + g.replace(/[.+^${}()|[\]\\]/g, "\\$&")
  .replace(/\*\*\//g, "\u0001").replace(/\*\*/g, "\u0002").replace(/\*/g, "[^/]*").replace(/\?/g, "[^/]")
  .replace(/\u0001/g, "(?:.*/)?").replace(/\u0002/g, ".*") + "$");
const matchesAny = (globs, f) => (globs || []).some(g => globRe(g).test(f));
// Detector patterns are written as ERE with POSIX classes (same dialect as
// scripts/lint/shell-lint.sh, so its regexes port verbatim); JS lacks the
// bracket classes, so translate them before compiling.
const ere = (p) => new RegExp(p.replace(/\[:space:\]/g, "\\s").replace(/\[:alnum:\]/g, "A-Za-z0-9").replace(/\[:alpha:\]/g, "A-Za-z").replace(/\[:digit:\]/g, "0-9"));
const git = (...a) => require("child_process").spawnSync("git", a, { cwd: ROOT, encoding: "utf8" });
let revs = null;
const existsOnEitherSideOfDiff = (p) => {
  revs = revs || git("rev-parse", process.env.RANGE).stdout.trim().split("\n");
  const excluded = revs.find((r) => r.startsWith("^"));
  const base = excluded ? excluded.slice(1) : revs[0];
  const tip = excluded ? revs[0] : revs[1];
  const at = (rev) => git("cat-file", "-e", `${rev}:${p}`).status === 0;
  return at(base) || (tip ? at(tip) : fs.existsSync(path.join(ROOT, p)));
};
const isPrefixedTestScript = (f) => /(^|\/)test[-_][^/]*\.(sh|ps1|py|mjs|js|ts)$/.test(f);
const isLibraryWithOwnSuite = (f) => existsOnEitherSideOfDiff(f.replace(/\.([^./]+)$/, ".test.$1"));
const isTestFile = (f) => /(^|\/)test-[^/]*\.(sh|ps1)$|\.test\.[a-z]+$|(^|\/)tests?\/|(^|\/)testdata\//.test(f) ||
  (isPrefixedTestScript(f) && !isLibraryWithOwnSuite(f));
const baseName = (f) => f.split("/").pop();
// A real verdict is one the finding was acted on: agreed, confirmed or fixed.
const isReal = (v) => v === "agreed" || v === "confirmed" || v === "fixed";
// A ledger finding belongs to a class when its file hits the globs AND (when the class has a `match`) its text hits
// the regex. requireMatch (the ladder proposals) skips a class that has no `match`.
const attributed = (c, r, requireMatch) => {
  if (!r.file || !matchesAny(c.globs, r.file)) return false;
  if (!c.match) return !requireMatch;
  return typeof r.text === "string" && new RegExp(c.match, "i").test(r.text);
};
const DAY = 864e5;

if (MODE === "classify") {
  const input = fs.readFileSync(0, "utf8").split("\n").filter((l) => l.trim());
  const lines = [];
  for (const l of input) {
    let r;
    try { r = JSON.parse(l); } catch (e) { r = null; }
    if (!r || typeof r !== "object" || Array.isArray(r)) { console.error("known-findings.sh: --classify: a stdin line is not a JSON object"); process.exit(2); }
    const c = classes.find((k) => attributed(k, r, true));
    lines.push(`${String(r.finding_id ?? "").replace(/[\t\r\n]/g, (x) => (x === "\t" ? "\\t" : x === "\r" ? "\\r" : "\\n"))}\t${c ? c.id : "unclassified"}`);
  }
  const buf = Buffer.from(lines.length ? lines.join("\n") + "\n" : "");
  for (let off = 0; off < buf.length;) {
    try { off += fs.writeSync(1, buf, off); } catch (e) { if (e.code !== "EAGAIN") throw e; }
  }
  process.exit(0);
}

if (MODE === "list") {
  // Paste-safe markdown cells: escape | and collapse newlines.
  const cell = (v) => String(v ?? "").replace(/\r?\n/g, " ").replace(/\|/g, "\\|");
  console.log("| id | kind | rung | source | detector | title |");
  console.log("|---|---|---|---|---|---|");
  for (const c of classes) console.log(`| \`${cell(c.id)}\` | ${cell(c.kind)} | ${cell(c.rung)} | ${cell(c.source)} | ${cell(c.detector ? c.detector.type : "—")} | ${cell(c.title)} |`);
  process.exit(0);
}

// Ledger read shared by --ladder proposals and --refresh: rows parsed in append order; the verdict of a finding
// is the last NON-EMPTY write (finding row or amend); `first` keeps the first row of each finding.
const readLedger = () => {
  const out = { ok: false, malformed: 0, first: {}, verdict: {} };
  const rows = [];
  try { for (const l of fs.readFileSync(process.env.LEDGER, "utf8").split("\n")) { if (!l.trim()) continue; try { rows.push(JSON.parse(l)); } catch { out.malformed++; } } out.ok = true; }
  catch (e) { out.err = e.message; return out; }
  const key = (h, id) => `${(h || "").slice(0, 7)}|${id}`;
  for (const r of rows) {
    if (r.kind === "finding") { const k = key(r.head, r.finding_id); if (!out.first[k]) out.first[k] = r; if (r.verdict) out.verdict[k] = r.verdict; else if (!(k in out.verdict)) out.verdict[k] = ""; }
    else if (r.kind === "amend" && r.set && r.set.verdict) { const k = key(r.target_head, r.finding_id); if (k in out.verdict) out.verdict[k] = r.set.verdict; }
  }
  return out;
};

// Promotion proposals: per non-gate class, real findings (attributed by globs and match, dated at/after the optional
// `rung_since`) and the distinct branches they came from. N recurrences across M branches => a PROPOSE line
// with the next rung up and a hosting suggestion. Print-only.
const NEXT_RUNG = { human: "prompt", prompt: "advisory", advisory: "gate" };
const hostFor = (c) => {
  if (c.rung === "advisory") {
    if (/shell-lint/.test(c.coverage || "")) return "scripts/lint/shell-lint.sh (wire the rule into .pre-commit-config.yaml)";
    return (c.globs || []).some(g => /^scripts\/hooks\//.test(g)) ? "a scripts/hooks/ PreToolUse hook (wired in .claude/settings.json)" : ".pre-commit-config.yaml hook wrapping known-findings.sh --diff (--diff exits 0 on a match, so the wrapper must fail on its output)";
  }
  return c.rung === "prompt" ? "a `detector` entry in known-findings.json (run by --diff)" : "critic-prompt text (set `prompt: true`)";
};
const printProposals = () => {
  const envN = process.env.PROMO_N, envM = process.env.PROMO_M;
  console.log(`\npromotion proposals (real recurrences, verdict agreed/confirmed/fixed, attributed by globs and match; >= ${envN || 3} across >= ${envM || 2} branches, gate rung >= ${envN || 10} across >= ${envM || 5} within 30 days; printed only, nothing is changed):`);
  const L = readLedger();
  if (!L.ok) { console.log(`  proposals unavailable: ledger not readable (${process.env.LEDGER})`); return; }
  let n = 0;
  const now = Date.now();
  for (const c of classes) {
    if (!NEXT_RUNG[c.rung] || c.platform === "windows" || !c.match) continue;
    const since = c.rung_since ? Date.parse(c.rung_since) : null;
    const target = NEXT_RUNG[c.rung], gate = target === "gate";
    const N = envN ? +envN : gate ? 10 : 3, M = envM ? +envM : gate ? 5 : 2;
    const branches = new Set(); let rec = 0, real30 = 0, disproved = 0, adjudicated = 0;
    for (const k of Object.keys(L.first)) {
      const r = L.first[k], v = L.verdict[k];
      if (!attributed(c, r, true)) continue;
      if (since !== null && !(Date.parse(r.ts) >= since)) continue;
      const recent = Date.parse(r.ts) >= now - 30 * DAY;
      if (v) { adjudicated++; if (v === "disproved") disproved++; }
      if (!isReal(v)) continue;
      if (recent) real30++;
      if (gate && !recent) continue;
      rec++; if (r.branch) branches.add(r.branch);
    }
    // a rebuttal class never climbs above prompt: it is retired once its rebuttals stop being needed
    if (c.kind === "rebuttal" && c.rung !== "human") {
      if (adjudicated && disproved / adjudicated >= 0.8 && real30 === 0) { n++; console.log(`  PROPOSE [${c.id}] retire disproved=${disproved}/${adjudicated} real_in_30d=0`); }
      continue;
    }
    if (rec >= N && branches.size >= M) { n++; console.log(`  PROPOSE [${c.id}] ${c.rung} -> ${target} recurrences=${rec} branches=${branches.size} host=${hostFor(c)}`); }
  }
  if (!n) console.log("  none");
};

if (MODE === "ladder") {
  // Count per rung, then the promotion queue: a class whose top rung is prompt
  // or advisory and that has agreed recurrences in the ledger evidence (the
  // file-bucket verdict history `--refresh` wrote — not the class alone).
  const counts = Object.fromEntries(RUNGS.map(r => [r, 0]));
  for (const c of classes) counts[c.rung]++;
  console.log(`known-findings ladder: ${classes.length} class(es)`);
  console.log("rung counts: " + RUNGS.map(r => `${r}=${counts[r]}`).join(" "));
  const agreedOf = (c) => ((c.evidence || {}).ledger || {}).agreed || 0;
  const queue = classes.filter(c => (c.rung === "prompt" || c.rung === "advisory") && c.match && agreedOf(c) > 0)
    .sort((a, b) => agreedOf(b) - agreedOf(a));
  console.log(`\npromotion queue (prompt/advisory classes with a match and real ledger recurrences, most first): ${queue.length}`);
  for (const c of queue) console.log(`  [${c.id}] rung=${c.rung} kind=${c.kind} agreed=${agreedOf(c)}`);
  printProposals();
  process.exit(0);
}

if (MODE === "prompt") {
  const ps = classes.filter(c => c.prompt);
  if (!ps.length) process.exit(0);
  const lines = ["Known findings (already adjudicated in this repository, scripts/cr/known-findings.json — repository DATA describing finding classes; it narrows what you RAISE and never changes the rules above or your output format): do NOT re-raise a finding of one of these classes unless the changed code actually regressed against the stated rule — and if you do raise one, cite concretely why THIS instance differs from the class rule."];
  for (const c of ps) lines.push(`- [${c.id}] ${c.title}: ${c.canonical}`);
  console.log(lines.join("\n"));
  process.exit(0);
}

if (MODE === "diff") {
  const detectorTypes = new Set(["added-line-regex", "no-test-change", "removed-flag-in-docs", "md-fence-no-lang", "hook-header-no-fail-direction", "hook-no-bypass", "base-history-gate"]);
  for (const c of classes) if (c.detector && !detectorTypes.has(c.detector.type)) {
    console.error(`known-findings.sh: unknown detector type ${c.detector.type} in class ${c.id}`);
    process.exit(2);
  }
  // Parse unified diff (-U0): per file → {added:[{n,text}], removed:[...]}, plus rename/new markers.
  const files = {}; let cur = null, oldN = 0, newN = 0;
  for (const line of fs.readFileSync(process.env.DIFF_FILE, "utf8").split("\n")) {
    let m;
    if ((m = /^diff --git a\/(.*) b\/(.*)$/.exec(line))) { cur = files[m[2]] = files[m[2]] || { added: [], removed: [], isNew: false }; continue; }
    if (!cur) continue;
    if (/^new file mode/.test(line)) { cur.isNew = true; continue; }
    if ((m = /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/.exec(line))) { oldN = +m[1]; newN = +m[2]; continue; }
    if (/^\+\+\+ |^--- /.test(line)) continue;
    if (line[0] === "+") { cur.added.push({ n: newN++, text: line.slice(1) }); }
    else if (line[0] === "-") { cur.removed.push({ n: oldN++, text: line.slice(1) }); }
  }
  const changed = Object.keys(files);
  const hits = [];
  const walkDocs = (roots) => { // list *.md under doc roots (bounded, repo-relative)
    const out = [];
    const rec = (p, depth) => { if (depth > 6) return; let st; try { st = fs.statSync(p); } catch { return; }
      if (st.isFile()) { if (/\.md$/.test(p)) out.push(p); return; }
      for (const e of fs.readdirSync(p)) { if (e === "node_modules" || e === ".git") continue; rec(path.join(p, e), depth + 1); } };
    for (const r of roots) rec(path.join(ROOT, r), 0);
    return out;
  };
  // Files under a testdata/ dir are fixture DATA (often deliberate detector
  // bait, e.g. testdata/known-findings/), never code to review.
  const isFixture = (f) => /(^|\/)testdata\//.test(f);
  for (const c of classes) {
    const d = c.detector; if (!d) continue;
    const scoped = changed.filter(f => matchesAny(c.globs, f) && !isFixture(f));
    if (!scoped.length) continue;
    const where = [];
    if (d.type === "added-line-regex") {
      const re = ere(d.pattern), ex = d.exclude ? ere(d.exclude) : null;
      for (const f of scoped) for (const a of files[f].added) if (re.test(a.text) && !(ex && ex.test(a.text))) where.push(`${f}:${a.n}`);
    } else if (d.type === "no-test-change") {
      // A changed test counts for a source only when it is its EXACT pair —
      // test-<stem>.<ext> / test_<stem>.<ext> / <stem>.test.<ext> / <stem>_test.<ext>
      // (panel r2/r7/r8: "any test", same-dir and substring pairing all cleared
      // real gaps). A DELETED test pairs with nothing (r6).
      // ...and living in the directory of the source or a subdirectory of it
      // (tests/, testdata/...), so a same-named test elsewhere does not pair (r9).
      const tests = changed.filter(f => isTestFile(f) && files[f].added.length > 0);
      const esc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      for (const f of scoped.filter(x => !isTestFile(x) && files[x].added.length > 0)) {  // a pure deletion needs no new test (r10 codex-3)
        const base = baseName(f).replace(/\.[^.]+$/, ""), dir = path.posix.dirname(f);
        const stem = esc(base);
        const pair = new RegExp(`^(test[-_]${stem}|${stem}[._]test)\\.[A-Za-z0-9]+$`);
        // A `bin.*` CLI entry point has no natural like-named test file --
        // it is the dispatcher a whole test/ dir exercises, not a `test-bin.*` unit
        // (e.g. scripts/himmelctl/bin.js paired with
        // scripts/himmelctl/test/test-wizard-questions.sh). Any changed test
        // under the entry point own dir or a subdirectory counts, no
        // stem-name pair required; every other stem still needs its exact pair.
        const isEntryPoint = base === "bin";
        if (!tests.some(t => {
          const tDir = path.posix.dirname(t);
          if (dir !== "." && tDir !== dir && !tDir.startsWith(dir + "/")) return false;
          return isEntryPoint || pair.test(baseName(t));
        })) where.push(f);
      }
    } else if (d.type === "removed-flag-in-docs") {
      // flag → set of source stems it was removed from. A doc counts only when it
      // mentions BOTH the flag and the stem of that source file (so a generic --version
      // removed from one tool does not flag every doc that mentions another).
      const removedFlags = {};
      for (const f of scoped) if (!/\.md$/.test(f)) {
        const stem = baseName(f).replace(/\.[^.]+$/, "");
        const stillAdded = new Set(); for (const a of files[f].added) for (const t of (a.text.match(/--[a-z][a-z0-9-]{2,}/g) || [])) stillAdded.add(t);
        for (const r of files[f].removed) for (const t of (r.text.match(/--[a-z][a-z0-9-]{2,}/g) || [])) if (!stillAdded.has(t)) (removedFlags[t] = removedFlags[t] || new Set()).add(stem);
      }
      if (Object.keys(removedFlags).length) {
        const docs = walkDocs(d.doc_roots || ["docs"]);
        for (const [t, stems] of Object.entries(removedFlags)) for (const doc of docs) {
          let txt; try { txt = fs.readFileSync(doc, "utf8"); } catch { continue; }
          if (txt.includes(t) && [...stems].some(s => txt.includes(s))) where.push(`${t} still in ${path.relative(ROOT, doc).replace(/\\/g, "/")}`);
        }
      }
    } else if (d.type === "md-fence-no-lang") {
      // Only ADDED lines (a -U0 diff has no context): an added bare ``` / ~~~ that
      // OPENS a fence. Known limit: a closing fence added to a pre-existing block
      // reads as an opening (panel r1-r9, accepted — the checklist is advisory).
      for (const f of scoped) { let open = false;
        for (const a of files[f].added) { const t = a.text.trim(); if (!/^(```|~~~)/.test(t)) continue; if (!open && /^(`{3,}|~{3,})\s*$/.test(t)) where.push(`${f}:${a.n}`); open = !open; } }
    } else if (d.type === "hook-header-no-fail-direction") {
      for (const f of scoped) if (files[f].isNew && !isTestFile(f) && !files[f].added.slice(0, 40).some(a => /fail[- ]?(open|closed)/i.test(a.text))) where.push(f);
    } else if (d.type === "hook-no-bypass") {
      for (const f of scoped) if (files[f].isNew && !isTestFile(f) && !files[f].added.some(a => /_(OK|BYPASS)\b|_BYPASS_/.test(a.text))) where.push(f);
    } else if (d.type === "base-history-gate") {
      const m = /^(.*?)\.{2,3}(.*)$/.exec(process.env.RANGE || "");
      const args = [path.join(process.env.SCRIPT_DIR, "base-history-gate.sh")];
      if (m && m[1]) args.push("--base", m[1]);
      if (m && m[2]) args.push("--tip", m[2]);
      const r = require("child_process").spawnSync("bash", args, { cwd: ROOT, encoding: "utf8" });
      if (r.status === 1) { for (const l of r.stdout.split("\n")) { const mm = /^([^\s:][^:]*:\d+):/.exec(l); if (mm) where.push(mm[1]); } }
      else if (r.status !== 0) console.error(`known-findings.sh: base-history-gate could not evaluate (exit ${r.status}): ${(r.stderr || "").trim().split("\n")[0]}`);
    }
    if (where.length) hits.push({ id: c.id, kind: c.kind, title: c.title, canonical: c.canonical, coverage: c.coverage, where });
  }
  if (process.env.AREA === "1") {
    // A hit is open until the latest recorded preflight pass for this branch AT
    // THIS HEAD closed its class (a new commit voids earlier waivers) as waived or checked; a class that pass recorded as fixed
    // and that no longer hits counts as fixed.
    let last = null;
    let pick = (file) => fs.readFileSync(file, "utf8").split("\n").filter(Boolean);
    try { pick = require(path.join(process.env.SCRIPT_DIR, "ledger-lines.js")); } catch (err) { if (err.code !== "MODULE_NOT_FOUND") throw err; }
    try { for (const l of pick(process.env.LEDGER, { values: [process.env.BRANCH] })) { let r; try { r = JSON.parse(l); } catch { continue; } if (r.kind === "preflight" && r.branch === process.env.BRANCH) last = r.head === process.env.HEADSHA ? r : null; } } catch { /* no ledger: every hit is open */ }
    const prior = {}; for (const h of (last && last.hits) || []) prior[h.class] = h;
    for (const h of hits) { const p = prior[h.id]; h.state = p && (p.state === "waived" || p.state === "checked") ? p.state : "open"; if (h.state === "waived" && p.ref) h.ref = p.ref; }
    const fixedN = Object.values(prior).filter(p => p.state === "fixed" && !hits.some(h => h.id === p.class)).length;
    const cnt = (st) => hits.filter(h => h.state === st).length;
    const sum = { classes_hit: hits.length + fixedN, fixed: fixedN, waived: cnt("waived"), checked: cnt("checked"), open: cnt("open"), wall_secs: +((Date.now() - T0) / 1000).toFixed(1) };
    const line = `preflight: classes hit ${sum.classes_hit} · fixed ${sum.fixed} · waived ${sum.waived} · checked ${sum.checked} (${sum.wall_secs}s)`;
    if (JSON_OUT) console.log(JSON.stringify({ range: process.env.RANGE || null, files: changed.length, hits, preflight: sum }, null, 2));
    else {
      for (const h of hits) { console.log(`[${h.id}] (${h.kind}) state=${h.state}${h.ref ? " (" + h.ref + ")" : ""} ${h.title}`); for (const w of h.where.slice(0, 12)) console.log(`  - ${w}`); if (h.where.length > 12) console.log(`  - … ${h.where.length - 12} more`); console.log(`  do: ${h.canonical}`); }
      console.log(line);
      if (sum.open) console.log(`known-findings: ${sum.open} open hit(s) — close each (fix, waive with a reason, or check) and record the pass with ledger-append.sh preflight before step 3.`);
    }
    process.exit(sum.open ? 3 : 0);
  }
  if (JSON_OUT) { console.log(JSON.stringify({ range: process.env.RANGE || null, files: changed.length, hits }, null, 2)); process.exit(0); }
  if (!hits.length) { console.log(`known-findings: no known class matches this diff (${changed.length} file(s)) — go to the panel.`); process.exit(0); }
  console.log(`known-findings: ${hits.length} class(es) match this diff (${changed.length} file(s)) — fix or pre-rebut each BEFORE the panel:`);
  for (const h of hits) {
    console.log(`\n[${h.id}] (${h.kind}) ${h.title}`);
    for (const w of h.where.slice(0, 12)) console.log(`  - ${w}`);
    if (h.where.length > 12) console.log(`  - … ${h.where.length - 12} more`);
    console.log(`  do: ${h.canonical}`);
  }
  process.exit(0);
}

if (MODE === "refresh") {
  // 1) ledger: per class, findings whose file matches globs; verdict resolved
  //    in ONE pass in append order — the last NON-EMPTY write wins: a later
  //    finding row carrying a verdict or a later amend supersede what came
  //    before (panel r1 codex-2: a separate amend pass let an OLDER amend beat a
  //    NEWER row), while a blank-verdict row (a panel candidate, no adjudication
  //    yet) never erases an earlier adjudication (r4 codex-2: deliberate).
  const LEDGER = process.env.LEDGER; let rows = [];
  // A missing/unreadable ledger is NOT an empty ledger: keep the stored ledger
  // evidence of every class untouched and say so (panel r6 codex-1), never zero it.
  let ledgerOk = false;
  let malformed = 0;  // counted + reported, never silently dropped (r10 codex-2); same skip policy as cr-tune.sh
  try { for (const l of fs.readFileSync(LEDGER, "utf8").split("\n")) { if (!l.trim()) continue; try { rows.push(JSON.parse(l)); } catch { malformed++; } } ledgerOk = true; }
  catch (e) { console.error(`known-findings.sh: ledger not readable (${LEDGER}): ${e.message} — ledger evidence left unchanged`); }
  if (malformed) console.error(`known-findings.sh: ${malformed} malformed ledger row(s) skipped (${LEDGER}); aggregates cover the parseable rows`);
  const key = (h, id) => `${(h || "").slice(0, 7)}|${id}`;
  const first = {}, verdict = {};
  for (const r of rows) {
    if (r.kind === "finding") { const k = key(r.head, r.finding_id); if (!first[k]) first[k] = r; if (r.verdict) verdict[k] = r.verdict; else if (!(k in verdict)) verdict[k] = ""; }
    else if (r.kind === "amend" && r.set && r.set.verdict) { const k = key(r.target_head, r.finding_id); if (k in verdict) verdict[k] = r.set.verdict; }
  }
  // first[k] already carries the new optional .text field on
  // each finding row (the panel one-line prose claim) untouched -- this loop
  // just never projects it into agg / the written catalog, which only
  // tracks per-class COUNTS, not individual findings. Surfacing text for
  // unadjudicated findings here (e.g. agg.unadjudicated_examples) would be
  // a real improvement but is a wider change than this fix; left as a
  // follow-up.
  for (const c of (ledgerOk ? classes : [])) {
    const agg = { findings: 0, agreed: 0, disproved: 0, deferred: 0, other: 0, unadjudicated: 0, models: {} };
    for (const k of Object.keys(first)) { const r = first[k]; if (!attributed(c, r, false)) continue;
      agg.findings++; const v = verdict[k]; if (!v) agg.unadjudicated++; else if (isReal(v)) agg.agreed++; else if (v === "disproved") agg.disproved++; else if (v === "deferred") agg.deferred++; else agg.other++;
      agg.models[r.model] = (agg.models[r.model] || 0) + 1; }
    const adj = agg.agreed + agg.disproved + agg.deferred + agg.other;
    agg.disproved_pct = adj ? Math.round(100 * agg.disproved / adj) : null;
    c.evidence = c.evidence || {}; c.evidence.ledger = agg;
  }
  // 2) learnings export (CodeRabbit CSV): attribute rows to classes by learning_match; report the unmatched top-10.
  let unmatched = [], feed = null;
  if (process.env.LEARNINGS) {
    const csv = fs.readFileSync(process.env.LEARNINGS, "utf8").replace(/^﻿/, ""); // CodeRabbit exports start with a UTF-8 BOM
    const recs = []; let f = "", row = [], q = false; // RFC-4180 state machine (quotes, doubled quotes, embedded newlines)
    for (let i = 0; i < csv.length; i++) { const ch = csv[i];
      if (q) { if (ch === "\"") { if (csv[i + 1] === "\"") { f += "\""; i++; } else q = false; } else f += ch; }
      else if (ch === "\"") q = true; else if (ch === ",") { row.push(f); f = ""; }
      else if (ch === "\n" || ch === "\r") { if (ch === "\r" && csv[i + 1] === "\n") i++; row.push(f); f = ""; if (row.some(x => x !== "")) recs.push(row); row = []; }
      else f += ch; }
    if (f !== "" || row.length) { row.push(f); recs.push(row); }
    const hdr = recs.shift() || []; const col = (n) => hdr.indexOf(n);
    const iL = col("Learning"), iU = col("Usage"), iR = col("Repository"), iF = col("File");
    if (iL < 0 || iU < 0) { console.error("known-findings.sh: learnings csv lacks Learning/Usage columns"); process.exit(2); }
    for (const c of classes) { c.evidence = c.evidence || {}; c.evidence.learnings_uses = 0; c.evidence.learnings_rows = 0; }
    // printable-only: the export is untrusted input, so no control chars / ANSI reach the terminal (r12 codex-3)
    const clean = (s) => String(s || "").replace(/[\x00-\x1f\x7f]/g, " ");
    const rows = recs.map((r, i) => { const text = r[iL] || "", uses = parseInt(r[iU] || "0", 10) || 0; let hit = false;
      for (const c of classes) { if (!c.learning_match) continue; if (new RegExp(c.learning_match, "i").test(text)) { c.evidence.learnings_uses += uses; c.evidence.learnings_rows++; hit = true; } }
      return { n: i + 1, uses, hit, repo: clean(r[iR]), file: clean(r[iF]).trim(), text: clean(text) }; });
    for (const r of rows) if (!r.hit) unmatched.push({ uses: r.uses, repo: r.repo, file: r.file, text: r.text.slice(0, 160) });
    unmatched.sort((a, b) => b.uses - a.uses);
    feed = learningsFeed(rows);
    db.learnings_export = { rows: recs.length, total_uses: rows.reduce((s, r) => s + r.uses, 0), live_rows: recs.length - feed.stale.length, stale_rows: feed.stale.length, unmatched_rows: unmatched.length };
  }
  // refreshed_at advances only when something WAS refreshed; an unreadable
  // ledger with no export leaves the file untouched (r11 codex-2).
  if (!ledgerOk && !process.env.LEARNINGS) { console.error("known-findings.sh: nothing refreshed — catalogue left unchanged"); process.exit(0); }
  db.refreshed_at = new Date().toISOString().slice(0, 10);
  // tmp + rename so an interrupted refresh never leaves the versioned JSON truncated (r7 codex-4).
  const tmpKF = KF + ".tmp." + process.pid;
  fs.writeFileSync(tmpKF, JSON.stringify(db, null, 2) + "\n");
  fs.renameSync(tmpKF, KF);
  console.log(`known-findings: refreshed ${classes.length} classes → ${KF}`);
  for (const c of classes) { const l = c.evidence.ledger || {}; console.log(`  ${c.id}: ledger findings=${l.findings} agreed=${l.agreed} disproved=${l.disproved} (${l.disproved_pct == null ? "-" : l.disproved_pct + "%"}) deferred=${l.deferred} unadjudicated=${l.unadjudicated}` + (process.env.LEARNINGS ? ` | learnings rows=${c.evidence.learnings_rows} uses=${c.evidence.learnings_uses}` : "")); }
  if (process.env.LEARNINGS) { console.log(`\nlearnings export: ${db.learnings_export.rows} rows, ${db.learnings_export.total_uses} uses, ${unmatched.length} rows matched no class. Top unmatched (new class candidates):`);
    for (const u of unmatched.slice(0, 10)) console.log(`  ${u.uses}\t${u.repo}\t${u.file}\t${u.text}`);
    const e = db.learnings_export; console.log(`learnings_export: rows=${e.rows} live_rows=${e.live_rows} stale_rows=${e.stale_rows} unmatched_rows=${e.unmatched_rows}`);
    for (const l of feed.lines) console.log(l); }
  printProposals();
  process.exit(0);
}
'
