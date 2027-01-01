#!/usr/bin/env bash
# shellcheck disable=SC2016  # Single quotes in node -e intentional (shell vars set via env)
# cr-tune.sh: mines the critic ledger for the signals /cr-tune turns into proposals.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX \
    GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

WINDOW=0
MIN_CITE=3
JSON=0
while [ $# -gt 0 ]; do
  case "$1" in
    --window)   [ $# -ge 2 ] || { echo "cr-tune.sh: --window requires an argument" >&2; exit 2; }; case "$2" in ''|*[!0-9]*) echo "cr-tune.sh: --window requires a non-negative integer" >&2; exit 2;; esac; WINDOW="$2"; shift 2;;
    --min-cite) [ $# -ge 2 ] || { echo "cr-tune.sh: --min-cite requires an argument" >&2; exit 2; }; case "$2" in ''|*[!0-9]*) echo "cr-tune.sh: --min-cite requires a non-negative integer" >&2; exit 2;; esac; MIN_CITE="$2"; shift 2;;
    --json)     JSON=1; shift;;
    -h|--help)
      cat <<'EOF'
Usage: cr-tune.sh [--window N] [--min-cite N] [--json]
Reads CR_LEDGER (default: $(git rev-parse --git-common-dir)/cr-critic-scores.jsonl)
and sibling <stem>.*.jsonl.zst archives without modifying them.

Reports per-model verdict stats, severity calibration, disproved clusters with
citations and re-litigation signals. --json prints models, calibration, clusters
and relitigation.
Exit: 0 on success (including an empty ledger), 2 for bad arguments, missing
zstd or an unreadable or empty archive or directory.
EOF
      exit 0 ;;
    *) echo "cr-tune.sh: unknown option $1" >&2; exit 2;;
  esac
done

ledger="${CR_LEDGER:-$(git rev-parse --git-common-dir 2>/dev/null)/cr-critic-scores.jsonl}"
read_ledger="$ledger"
merged_ledger=""
trap '[ -z "$merged_ledger" ] || rm -f "$merged_ledger"' EXIT
if [ -n "$ledger" ]; then
  merged_ledger="$(mktemp -t cr-tune-merged.XXXXXX)" || { echo "cr-tune.sh: mktemp failed" >&2; exit 2; } # prim-ok: standalone script, the template form is portable
  LEDGER="$ledger" MERGED="$merged_ledger" node -e '
const fs = require("fs"), path = require("path"), cp = require("child_process");
const lp = process.env.LEDGER, out = process.env.MERGED;
const resolveDir = (p) => {
  try { return fs.realpathSync(p); } catch (err) {
    if (err && err.code === "ENOENT") return p;
    console.error("cr-tune.sh: cannot resolve ledger directory: " + (err && err.message || err));
    process.exit(2);
  }
};
const stepPath = (baseDir, rel) => {
  const parts = rel.split(path.sep);
  let acc = path.isAbsolute(rel) ? path.parse(rel).root : resolveDir(baseDir);
  for (let i = 0; i < parts.length - 1; i++) {
    const seg = parts[i];
    if (!seg || seg === ".") continue;
    acc = seg === ".." ? path.dirname(resolveDir(acc)) : resolveDir(path.join(acc, seg));
  }
  const last = parts[parts.length - 1];
  if (!last || last === ".") return acc;
  return last === ".." ? path.dirname(resolveDir(acc)) : path.join(resolveDir(acc), last);
};
let cur = stepPath(process.cwd(), lp);
for (let hop = 0; ; hop++) {
  let st;
  try { st = fs.lstatSync(cur); } catch (err) {
    if (err && err.code === "ENOENT") break;
    console.error("cr-tune.sh: cannot stat ledger path: " + (err && err.message || err));
    process.exit(2);
  }
  if (!st.isSymbolicLink()) break;
  if (hop >= 40) {
    console.error("cr-tune.sh: too many symbolic links resolving ledger path");
    process.exit(2);
  }
  let link;
  try { link = fs.readlinkSync(cur); } catch (err) {
    console.error("cr-tune.sh: cannot read ledger symlink: " + (err && err.message || err));
    process.exit(2);
  }
  cur = stepPath(path.dirname(cur), link);
}
const dir = resolveDir(path.dirname(cur)), name = path.basename(cur);
const prefix = (name.endsWith(".jsonl") ? name.slice(0, -6) : name) + ".";
let archives = [];
try {
  archives = fs.readdirSync(dir).filter(n => n.startsWith(prefix) && n.slice(prefix.length).endsWith(".jsonl.zst")).sort().map(n => path.join(dir, n));
} catch (err) {
  if (err && err.code === "ENOENT") { archives = []; }
  else { console.error("cr-tune.sh: cannot list ledger directory: " + (err && err.message || err)); process.exit(2); }
}
if (!archives.length) process.exit(3);
const seen = new Set(), lines = [];
const push = (text) => {
  for (const l of text.split("\n")) {
    if (!l.trim() || seen.has(l)) continue;
    seen.add(l); lines.push(l);
  }
};
for (const a of archives) {
  const r = cp.spawnSync("zstd", ["-dcq", "--", a], { encoding: "utf8", maxBuffer: 1 << 29 });
  if (r.error && r.error.code === "ENOENT") {
    console.error("cr-tune.sh: zstd is not installed");
    process.exit(2);
  }
  if (r.error || r.status !== 0) {
    console.error("cr-tune.sh: cannot read ledger archive " + path.basename(a));
    process.exit(2);
  }
  if (!(r.stdout || "").trim()) {
    console.error("cr-tune.sh: ledger archive is empty " + path.basename(a));
    process.exit(2);
  }
  push(r.stdout);
}
if (fs.existsSync(cur)) push(fs.readFileSync(cur, "utf8"));
fs.writeFileSync(out, lines.length ? lines.join("\n") + "\n" : "", "utf8");
'
  merge_rc=$?
  if [ "$merge_rc" -eq 0 ]; then
    read_ledger="$merged_ledger"
  elif [ "$merge_rc" -eq 3 ]; then
    rm -f "$merged_ledger"; merged_ledger=""
  else
    exit "$merge_rc"
  fi
fi

if [ ! -f "$read_ledger" ] || [ ! -s "$read_ledger" ]; then
  echo "no critic scores recorded yet (ledger: $ledger)"
  exit 0
fi

WINDOW="$WINDOW" MIN_CITE="$MIN_CITE" JSON="$JSON" LEDGER="$read_ledger" node -e '
const fs = require("fs");
const WINDOW_N  = Number(process.env.WINDOW);
const MIN_CITE  = Number(process.env.MIN_CITE);
const JSON_OUT  = process.env.JSON === "1";
const ledger    = process.env.LEDGER;

const records = [];
for (const l of fs.readFileSync(ledger, "utf8").split("\n").filter(Boolean)) {
  try { records.push(JSON.parse(l)); } catch (_) { /* skip malformed */ }
}

let recs = records;
if (WINDOW_N > 0) {
  const headTs = {};
  for (const r of records) {
    if (!r.head) continue;
    if (!headTs[r.head] || r.ts < headTs[r.head]) headTs[r.head] = r.ts;
  }
  const allHeads = Object.entries(headTs).sort((a,b)=>a[1]<b[1]?-1:1).map(e=>e[0]);
  const win = new Set(allHeads.slice(-WINDOW_N));
  recs = records.filter(r => !r.head || win.has(r.head));
}

const findings = recs.filter(r => r.kind === "finding");
const avails   = recs.filter(r => r.kind === "avail");

const VALID_VERDICTS = new Set(["agreed","disproved","conflict","unaddressed"]);
const models = {};
for (const f of findings) {
  const m = models[f.model] = models[f.model] || { model: f.model, n: 0, agreed: 0, disproved: 0, conflict: 0, unaddressed: 0, avail_ok: 0, avail_n: 0 };
  m.n++;
  if (VALID_VERDICTS.has(f.verdict)) m[f.verdict]++;
}
for (const a of avails) {
  const m = models[a.model] = models[a.model] || { model: a.model, n: 0, agreed: 0, disproved: 0, conflict: 0, unaddressed: 0, avail_ok: 0, avail_n: 0 };
  m.avail_n++;
  if (a.status === "ok") m.avail_ok++;
}
const modelRows = Object.values(models).sort((a,b)=>b.n-a.n);

const calibMap = {};
for (const f of findings) {
  const k = f.model + " " + (f.severity || "?");
  const c = calibMap[k] = calibMap[k] || { model: f.model, severity: f.severity || "?", n: 0, disproved: 0 };
  c.n++;
  if (f.verdict === "disproved") c.disproved++;
}
const calibration = Object.values(calibMap)
  .filter(c => c.n >= MIN_CITE && c.disproved / c.n >= 0.8)
  .sort((a,b)=>b.disproved-a.disproved);

const bucketOf = (file) => {
  const base = (file || "").split("/").pop() || "";
  if (/^test-|[-_.]test\./.test(base)) return "test-fixture";
  const segs = (file || "").split("/");
  return segs.slice(0, Math.min(2, Math.max(1, segs.length - 1))).join("/") || "(root)";
};
const clusterMap = {};
for (const f of findings) {
  if (f.verdict !== "disproved") continue;
  const k = f.model + " " + bucketOf(f.file);
  const c = clusterMap[k] = clusterMap[k] || { model: f.model, bucket: bucketOf(f.file), n: 0, citations: [] };
  c.n++;
  c.citations.push({ ts: f.ts, head: f.head, id: f.finding_id, file: f.file, line: f.line });
}
const clusters = Object.values(clusterMap).filter(c => c.n >= MIN_CITE).sort((a,b)=>b.n-a.n);

const relitMap = {};
for (const f of findings) {
  if (!/-r(?:[2-9]|[1-9][0-9]+)-/.test(f.finding_id || "")) continue;
  const m = relitMap[f.model] = relitMap[f.model] || { model: f.model, n: 0, disproved: 0, citations: [] };
  m.n++;
  if (f.verdict === "disproved") m.disproved++;
  m.citations.push({ ts: f.ts, head: f.head, id: f.finding_id, file: f.file, line: f.line, verdict: f.verdict });
}
const relitigation = Object.values(relitMap).sort((a,b)=>b.n-a.n);

const out = { models: modelRows, calibration, clusters, relitigation };
if (JSON_OUT) { console.log(JSON.stringify(out, null, 2)); process.exit(0); }

const pct = (a,b) => b ? Math.round(100*a/b) + "%" : "-";
console.log("== per-model verdicts ==");
for (const m of modelRows) {
  console.log(`${m.model}: n=${m.n} agreed=${m.agreed} (${pct(m.agreed,m.n)}) disproved=${m.disproved} (${pct(m.disproved,m.n)}) conflict=${m.conflict} unaddressed=${m.unaddressed} avail=${m.avail_ok}/${m.avail_n} ok`);
}
console.log("");
console.log("== severity calibration flags (n>=" + MIN_CITE + ", disproved>=80%) ==");
if (!calibration.length) console.log("(none)");
for (const c of calibration) {
  console.log(`${c.model} ${c.severity}: ${c.disproved}/${c.n} disproved (${pct(c.disproved,c.n)})`);
}
console.log("");
console.log("== disproved clusters (n>=" + MIN_CITE + ") ==");
if (!clusters.length) console.log("(none)");
for (const c of clusters) {
  console.log(`${c.model} ${c.bucket}: ${c.n} disproved`);
  for (const t of c.citations) console.log(`  - ${t.ts} ${t.head} ${t.id} ${t.file}:${t.line}`);
}
console.log("");
console.log("== re-litigation signals (finding_id round markers -rN-) ==");
if (!relitigation.length) console.log("(none)");
for (const r of relitigation) {
  console.log(`${r.model}: ${r.n} round-marker findings, ${r.disproved} disproved`);
  for (const t of r.citations) console.log(`  - ${t.ts} ${t.head} ${t.id} ${t.file}:${t.line} ${t.verdict}`);
}
'
