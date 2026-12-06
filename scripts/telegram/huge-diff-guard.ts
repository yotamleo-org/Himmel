// scripts/telegram/huge-diff-guard.ts. The huge-diff lane guard.
//
// Live incident (2026-08): two consecutive claudex dispatches died before
// editing a single file with "Prompt is too long · automatic compaction
// failed: summarization produced empty response". Root cause: the target
// branch had regenerated the TRACKED, generated artifact
// graphify-out/graph.json (~15 MB / ~430k lines), so a worker orienting
// itself with `git diff main` ingested ~408k diff lines and blew its context
// window. The error named nothing useful, so the first diagnosis ("the brief
// is too dense") was wrong and cost a second failed dispatch to disprove.
//
// The .gitattributes `-diff` entries (PR #1686, same ticket) already make git
// report the two graph artifacts as `Bin` instead of hundreds of thousands of
// diff lines, but they only protect a worktree whose TREE carries the entry:
// a branch that predates #1686 and regenerated the graph still explodes when
// ITS worktree runs `git diff main`, and a huge non-artifact file regenerates
// the same failure class on any repo. This guard is the lane-boundary
// backstop: name the dominating file BY NAME and its share, before the worker
// launches, so the next misdiagnosis has the actual cause in the dispatch log.
//
// WARN-ONLY and FAIL-OPEN by design: a legitimately large branch must still
// dispatch (unattended runs fail LOUD, never block); the guard
// only makes the hazard visible. A probe that cannot evaluate (no default-
// branch ref, broken git, a timed-out probe, git's rename-limit overflow, a
// synthetic test repo) still dispatches, but logs exactly ONE stderr line per
// fail-open path. A silent fail-open cannot be told apart from "no hazard".
// The happy paths (hazard found, clean diff) log nothing.
//
// Shared seam (the defect class this repo keeps re-learning): ONE predicate
// in this module, imported by both spawn-glm.ts and spawn-claudex.ts, never
// copy-pasted into the two spawners (the moonshot fence bypass, PR #1680, and
// the openrouter first-match-wins bug, #1691, were both a predicate written
// twice and drifting).

// Thresholds, named once (round-guard convention: a number stated in a
// comment drifts from the code, the code is the only home).
// A path "dominates" when BOTH hold:
//   - it is >= HUGE_DIFF_SHARE of the branch's changed-path bytes, and
//   - it is >= HUGE_DIFF_MIN_BYTES in absolute size.
// The byte floor keeps the warning off small branches whose single touched
// file is trivially 100% of the diff; the share keeps it off genuinely large
// multi-file work. The incident file was ~15 MB at ~99% of its branch.
export const HUGE_DIFF_SHARE = 0.9;
export const HUGE_DIFF_MIN_BYTES = 1 << 20;

export type GitProbe = (args: string[], cwd: string) => { code: number; stdout: string; stderr: string };

export const HUGE_DIFF_PROBE_TIMEOUT_MS = 15_000;
export const PROBE_TIMED_OUT = "timed out";

export function gitProbe(args: string[], cwd: string): { code: number; stdout: string; stderr: string } {
  const env = Number(process.env.HUGE_DIFF_PROBE_TIMEOUT_MS);
  const timeout = Number.isFinite(env) && env > 0 ? env : HUGE_DIFF_PROBE_TIMEOUT_MS;
  const t0 = Date.now();
  const r = Bun.spawnSync(["git", "-C", cwd, ...args], { stdout: "pipe", stderr: "pipe", env: process.env, timeout, killSignal: "SIGKILL" });
  const stderr = r.stderr.toString();
  if (r.exitCode !== 0 && Date.now() - t0 >= timeout) {
    return { code: -1, stdout: "", stderr: `git ${args[0] ?? ""} ${PROBE_TIMED_OUT} after ${timeout}ms${stderr ? `: ${stderr}` : ""}` };
  }
  return { code: r.exitCode ?? -1, stdout: r.stdout.toString(), stderr };
}

export function parseLsTreeSizes(out: string): Map<string, number> {
  const sizes = new Map<string, number>();
  for (const entry of out.split("\0")) {
    const tab = entry.indexOf("\t");
    if (tab < 0) continue;
    const meta = entry.slice(0, tab).split(/\s+/);
    const path = entry.slice(tab + 1);
    if (meta[1] !== "blob") continue;
    const size = Number(meta[3]);
    if (Number.isFinite(size) && size >= 0) sizes.set(path, size);
  }
  return sizes;
}

export function changedPathBytes(
  probe: GitProbe, cwd: string, base: string, branch: string,
): { ok: true; mergeBase: string; paths: { path: string; bytes: number }[] } | { ok: false; error: string } {
  const mb = probe(["merge-base", base, branch], cwd);
  if (mb.code !== 0) return { ok: false, error: `git merge-base ${base} ${branch}: ${mb.stderr.trim()}` };
  const mergeBase = mb.stdout.trim().split("\n")[0];
  const names = probe(["diff", "--name-only", "-z", "--no-renames", `${mergeBase}...${branch}`], cwd);
  if (names.code !== 0) return { ok: false, error: `git diff --name-only --no-renames ${mergeBase}...${branch}: ${names.stderr.trim()}` };
  const paths = names.stdout.split("\0").filter(Boolean);
  if (paths.length === 0) return { ok: true, mergeBase, paths: [] };
  const branchSizes = parseLsTreeSizes(probe(["ls-tree", "-r", "-l", "-z", branch], cwd).stdout);
  const mergeBaseSizes = parseLsTreeSizes(probe(["ls-tree", "-r", "-l", "-z", mergeBase], cwd).stdout);
  return {
    ok: true,
    mergeBase,
    paths: paths.map((path) => ({ path, bytes: Math.max(branchSizes.get(path) ?? 0, mergeBaseSizes.get(path) ?? 0) })),
  };
}

export function findDominatingPath(paths: { path: string; bytes: number }[]):
  | { path: string; bytes: number; share: number; totalBytes: number; pathCount: number }
  | null {
  let total = 0;
  let top: { path: string; bytes: number } | undefined;
  for (const p of paths) {
    total += p.bytes;
    if (!top || p.bytes > top.bytes) top = p;
  }
  if (!top || top.bytes < HUGE_DIFF_MIN_BYTES) return null;
  const share = total > 0 ? top.bytes / total : 0;
  if (share < HUGE_DIFF_SHARE) return null;
  return { ...top, share, totalBytes: total, pathCount: paths.length };
}

export function parseNameStatusRenames(out: string): { oldPath: string; newPath: string }[] {
  const pairs: { oldPath: string; newPath: string }[] = [];
  const fields = out.split("\0").filter(Boolean);
  for (let i = 0; i < fields.length;) {
    const status = fields[i];
    if (status.startsWith("R")) pairs.push({ oldPath: fields[i + 1], newPath: fields[i + 2] });
    i += 1 + (status.startsWith("R") ? 2 : 1);
  }
  return pairs;
}

export function parseNameStatusRows(out: string): { status: string; paths: string[] }[] {
  const rows: { status: string; paths: string[] }[] = [];
  const fields = out.split("\0").filter(Boolean);
  for (let i = 0; i < fields.length;) {
    const n = fields[i].startsWith("R") || fields[i].startsWith("C") ? 2 : 1;
    rows.push({ status: fields[i], paths: fields.slice(i + 1, i + 1 + n) });
    i += 1 + n;
  }
  return rows;
}

export function mergeRenamePairs(
  paths: { path: string; bytes: number }[],
  pairs: { oldPath: string; newPath: string; scale?: number }[],
): { path: string; bytes: number }[] {
  const byPath = new Map(paths.map((p) => [p.path, p]));
  const grouped: { path: string; bytes: number }[] = [];
  const consumed = new Set<string>();
  for (const pair of pairs) {
    const oldSide = byPath.get(pair.oldPath);
    const newSide = byPath.get(pair.newPath);
    if (!oldSide || !newSide) continue;
    consumed.add(pair.oldPath);
    consumed.add(pair.newPath);
    grouped.push({ path: `${pair.oldPath} -> ${pair.newPath}`, bytes: (oldSide.bytes + newSide.bytes) * (pair.scale ?? 1) });
  }
  for (const p of paths) if (!consumed.has(p.path)) grouped.push(p);
  return grouped;
}

export function resolveDefaultBranch(probe: GitProbe, cwd: string): string {
  const resolve = (name: string): string | null => {
    if (probe(["rev-parse", "--verify", "--quiet", `refs/heads/${name}`], cwd).code === 0) return name;
    if (probe(["rev-parse", "--verify", "--quiet", `refs/remotes/origin/${name}`], cwd).code === 0) return `origin/${name}`;
    return null;
  };
  const head = probe(["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"], cwd);
  if (head.code === 0) {
    const b = head.stdout.trim().replace(/^origin\//, "");
    const r = b ? resolve(b) : null;
    if (r) return r;
  }
  if (probe(["rev-parse", "--verify", "--quiet", "refs/heads/main"], cwd).code === 0) return "main";
  if (probe(["rev-parse", "--verify", "--quiet", "refs/heads/master"], cwd).code === 0) return "master";
  const cfg = probe(["config", "init.defaultBranch"], cwd);
  if (cfg.code === 0 && cfg.stdout.trim() !== "") {
    const r = resolve(cfg.stdout.trim());
    if (r) return r;
  }
  const remote = (name: string): string | null =>
    probe(["rev-parse", "--verify", "--quiet", `refs/remotes/origin/${name}`], cwd).code === 0 ? `origin/${name}` : null;
  const mainRef = remote("main");
  const masterRef = remote("master");
  if (mainRef && masterRef) return mainRef;
  if (mainRef) return mainRef;
  if (masterRef) return masterRef;
  return "main";
}

export function checkHugeDiff(
  lane: string,
  args: { cwd: string; branch: string; base?: string },
  rawProbe: GitProbe = gitProbe,
): { note?: string } {
  const logged = new Set<string>();
  const failOpen = (kind: string, detail: string) => {
    if (logged.has(kind)) return;
    logged.add(kind);
    console.error(`${lane}: huge-diff guard fail-open (${kind}): ${detail.trim().split("\n")[0]} — dispatching without the check`);
  };
  let timedOut = false;
  const probe: GitProbe = (a, cwd) => {
    if (timedOut) return { code: -1, stdout: "", stderr: `git ${a[0]} skipped: ${PROBE_TIMED_OUT}` };
    const r = rawProbe(a, cwd);
    if (r.code !== 0 && r.stderr.includes(PROBE_TIMED_OUT)) {
      timedOut = true;
      failOpen("timeout", r.stderr);
    }
    return r;
  };
  const renameLimit = (stderr: string) => /exhaustive rename detection was skipped|renameLimit/i.test(stderr);
  try {
    const base = args.base ?? resolveDefaultBranch(probe, args.cwd);
    const res = changedPathBytes(probe, args.cwd, base, args.branch);
    if (!res.ok) {
      if (!timedOut) failOpen("probe failure", res.error);
      return {};
    }
    let paths = res.paths;
    const range = `${res.mergeBase}...${args.branch}`;
    const worker = probe(["diff", "--name-status", "-z", range], args.cwd);
    if (worker.code !== 0 && !timedOut) failOpen("worker probe failure", `git diff --name-status ${range}: ${worker.stderr}`);
    if (renameLimit(worker.stderr)) failOpen("rename-limit overflow", worker.stderr);
    if (worker.code === 0) {
      const rows = parseNameStatusRows(worker.stdout);
      const attributedPairs = rows
        .filter((r) => r.status.startsWith("R") && r.paths.length === 2)
        .map((r) => ({ oldPath: r.paths[0], newPath: r.paths[1], scale: 1 - Math.min(100, Number(r.status.slice(1)) || 0) / 100 }));
      const attributed = new Set(attributedPairs.flatMap((p) => [p.oldPath, p.newPath]));
      let pairs = attributedPairs;
      const hasDelete = rows.some((r) => r.status === "D");
      const hasAdd = rows.some((r) => r.status === "A");
      if (hasDelete && hasAdd) {
        const loose = probe(["diff", "--name-status", "-z", "-M1%", "-l2000", range], args.cwd);
        if (loose.code !== 0 && !timedOut) failOpen("loose probe failure", `git diff --name-status -M1% ${range}: ${loose.stderr}`);
        if (renameLimit(loose.stderr)) failOpen("rename-limit overflow", loose.stderr);
        if (loose.code === 0) {
          const unattributed = parseNameStatusRenames(loose.stdout).filter((p) => !attributed.has(p.oldPath) && !attributed.has(p.newPath));
          pairs = [...attributedPairs, ...unattributed];
        }
      }
      paths = mergeRenamePairs(paths, pairs);
    }
    const dom = findDominatingPath(paths);
    if (!dom) return {};
    const mib = (n: number) => `${(n / (1024 * 1024)).toFixed(1)} MiB`;
    const printable = (s: string) => s.replace(/[\p{Cc}\p{Cf}\u2028\u2029]/gu, (c) => `\\u${c.codePointAt(0)!.toString(16).padStart(4, "0")}`);
    const b = printable(base);
    const br = printable(args.branch);
    return {
      note: `${lane}: WARNING (huge-diff guard): ${b}...${br} is dominated by ONE file — ${printable(dom.path)} is ${mib(dom.bytes)}, ${(dom.share * 100).toFixed(1)}% of the ${mib(dom.totalBytes)} across ${dom.pathCount} changed path(s). A worker that orients itself with \`git diff ${b}...${br}\` can blow its context window on this one file (two claudex dispatches died exactly this way — "prompt is too long", and nothing in the error named the file). Dispatching anyway (fail-open): scope diffs by path (\`git diff ${b}...${br} -- <path>\`), never ingest the whole branch diff.`,
    };
  } catch (e) {
    failOpen("probe threw", e instanceof Error ? e.message : String(e));
    return {};
  }
}
