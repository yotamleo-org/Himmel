// scripts/telegram/huge-diff-guard.test.ts. Huge-diff lane guard.
//
// The real-git cases build the fixture from the SHIPPED artifacts, the
// tracked graphify-out/graph.json and the repo-root .gitattributes, copied
// byte-for-byte into a temp repo, never a hand-written mini-mock: this repo
// has had three incidents of a green suite proving nothing because the
// fixture diverged from what shipped.
import { expect, test } from "bun:test";
import { join, resolve } from "node:path";
import { tmpdir } from "node:os";
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, appendFileSync, writeFileSync, readFileSync, existsSync } from "node:fs";
import {
  HUGE_DIFF_SHARE,
  HUGE_DIFF_MIN_BYTES,
  parseLsTreeSizes,
  changedPathBytes,
  findDominatingPath,
  checkHugeDiff,
  resolveDefaultBranch,
  parseNameStatusRenames,
  mergeRenamePairs,
  gitProbe,
} from "./huge-diff-guard";

const GIT_TEST_TIMEOUT_MS = 60_000;

const rmQuiet = (p: string) => { try { rmSync(p, { recursive: true, force: true }); } catch (_) {} };

test("parseLsTreeSizes: parses blob sizes by the tab separator, skips non-blob rows", () => {
  const out = [
    "100644 blob 16ea5269ac3b4864665b688b18de1af8313ba4d3 1217325\tgraphify-out/graph.json",
    "100644 blob ac5d40f9b63f6e8a6aec27d3030ef3da0caa5345 56227\tgraphify-out/GRAPH_REPORT.md",
    "160000 commit a90d1a0aaae4a8f4d1c1c9e2f0e6d4a1b2c3d4e5 -\tvendor/submodule",
    "garbage line without a tab",
  ].join("\0");
  const sizes = parseLsTreeSizes(out);
  expect(sizes.get("graphify-out/graph.json")).toBe(1217325);
  expect(sizes.get("graphify-out/GRAPH_REPORT.md")).toBe(56227);
  expect(sizes.has("vendor/submodule")).toBe(false);
  expect(sizes.size).toBe(2);
});

test("parseLsTreeSizes: git PADS the size column (`ls-tree -l` right-aligns it), so meta is whitespace-run separated, never single-space split", () => {
  const out = [
    "100644 blob ac5d40f9b63f6e8a6aec27d3030ef3da0caa5345   56227\tgraphify-out/GRAPH_REPORT.md",
    "100644 blob 16ea5269ac3b4864665b688b18de1af8313ba4d3 1217325\tgraphify-out/graph.json",
  ].join("\0");
  const sizes = parseLsTreeSizes(out);
  expect(sizes.get("graphify-out/GRAPH_REPORT.md")).toBe(56227);
  expect(sizes.get("graphify-out/graph.json")).toBe(1217325);
});

const MiB = 1024 * 1024;

test("findDominatingPath: one huge path among small ones dominates, with its share", () => {
  const dom = findDominatingPath([
    { path: "graphify-out/graph.json", bytes: 15 * MiB },
    { path: "src/a.ts", bytes: 3_000 },
    { path: "docs/b.md", bytes: 900 },
  ]);
  expect(dom?.path).toBe("graphify-out/graph.json");
  expect(dom?.share).toBeGreaterThanOrEqual(HUGE_DIFF_SHARE);
  expect(dom?.pathCount).toBe(3);
});

test("findDominatingPath: a big file below the share threshold does NOT dominate", () => {
  expect(findDominatingPath([
    { path: "big-a.bin", bytes: 2 * MiB },
    { path: "big-b.bin", bytes: 2 * MiB },
  ])).toBeNull();
});

test("findDominatingPath: 100% share but under the byte floor does NOT dominate (small branch)", () => {
  expect(findDominatingPath([{ path: "only-file.ts", bytes: HUGE_DIFF_MIN_BYTES - 1 }])).toBeNull();
});

test("findDominatingPath: exactly at both thresholds dominates (boundary)", () => {
  const dom = findDominatingPath([{ path: "only-file.bin", bytes: HUGE_DIFF_MIN_BYTES }]);
  expect(dom?.share).toBe(1);
});

test("findDominatingPath: empty input -> null (a branch with no diff is silent)", () => {
  expect(findDominatingPath([])).toBeNull();
});

test("parseNameStatusRenames: R rows carry TWO paths and pair them; every other status advances by one", () => {
  const out = ["M\0src/a.ts\0", "R100\0old/big.json\0new/big.json\0", "D\0gone.txt\0", "A\0added.txt\0"].join("");
  expect(parseNameStatusRenames(out)).toEqual([{ oldPath: "old/big.json", newPath: "new/big.json" }]);
});

test("mergeRenamePairs: a detected pair becomes ONE hazard at the SUM of both sides — everything else passes through", () => {
  const merged = mergeRenamePairs(
    [
      { path: "old/big.json", bytes: 5 * MiB },
      { path: "new/big.json", bytes: 4 * MiB },
      { path: "src.ts", bytes: 10 },
    ],
    [{ oldPath: "old/big.json", newPath: "new/big.json" }],
  );
  expect(merged).toEqual([
    { path: "old/big.json -> new/big.json", bytes: 9 * MiB },
    { path: "src.ts", bytes: 10 },
  ]);
  expect(findDominatingPath([
    { path: "old/big.json", bytes: 5 * MiB },
    { path: "new/big.json", bytes: 4 * MiB },
    { path: "src.ts", bytes: 10 },
  ])).toBeNull();
  expect(findDominatingPath(merged)?.path).toBe("old/big.json -> new/big.json");
});

test("checkHugeDiff: a dominating probe yields a WARNING naming lane, path, and share — and NOTHING else (warn-only)", () => {
  const lsOut = "100644 blob aa 16000000\tgraphify-out/graph.json\0" + "100644 blob bb 2000\tsrc/a.ts\0";
  let call = 0;
  const probe = () => {
    call++;
    if (call === 1) return { code: 0, stdout: "0123456789abcdef0123456789abcdef01234567\n", stderr: "" };
    if (call === 2) return { code: 0, stdout: "graphify-out/graph.json\0src/a.ts\0", stderr: "" };
    return { code: 0, stdout: lsOut, stderr: "" };
  };
  const res = checkHugeDiff("spawn-glm", { cwd: "/nowhere", branch: "glm/x", base: "main" }, probe);
  expect(res.note).toBeDefined();
  expect(res.note).toContain("spawn-glm");
  expect(res.note).toContain("graphify-out/graph.json");
  expect(res.note).toMatch(/[0-9]+\.[0-9]%/);
  expect(res.note).toContain("fail-open");
  expect(Object.keys(res)).toEqual(["note"]);
});

test("checkHugeDiff: a failed probe (missing base ref) is SILENT — {}, never a refusal, never a throw", () => {
  expect(checkHugeDiff("spawn-glm", { cwd: "/nowhere", branch: "b", base: "no-such-ref" }, () => ({ code: 128, stdout: "", stderr: "fatal: ambiguous argument" }))).toEqual({});
});

test("checkHugeDiff: a THROWING probe (unresolvable git) is silent {}", () => {
  expect(checkHugeDiff("spawn-glm", { cwd: "/nowhere", branch: "b" }, (() => { throw new Error("spawn ENOENT"); }) as typeof gitProbe)).toEqual({});
});

test("checkHugeDiff: a dominating path containing a NEWLINE is printed escaped — the note never carries a raw control character", () => {
  const evil = "evil\nalternate WARNING: totally fine";
  const lsOut = `100644 blob aa 16000000\t${evil}\0` + "100644 blob bb 2000\tsrc/a.ts\0";
  let call = 0;
  const probe = () => {
    call++;
    if (call === 1) return { code: 0, stdout: "0123456789abcdef0123456789abcdef01234567\n", stderr: "" };
    if (call === 2) return { code: 0, stdout: `${evil}\0src/a.ts\0`, stderr: "" };
    return { code: 0, stdout: lsOut, stderr: "" };
  };
  const res = checkHugeDiff("spawn-glm", { cwd: "/nowhere", branch: "glm/x", base: "main" }, probe);
  expect(res.note).toBeDefined();
  expect(res.note).toContain("evil\\u000aalternate");
  expect(res.note).not.toContain("evil\nalternate");
  const ctrl = (path: string) => {
    let c = 0;
    return () => {
      c++;
      if (c === 1) return { code: 0, stdout: "0123456789abcdef0123456789abcdef01234567\n", stderr: "" };
      if (c === 2) return { code: 0, stdout: `${path}\0src/a.ts\0`, stderr: "" };
      return { code: 0, stdout: `100644 blob aa 16000000\t${path}\0` + "100644 blob bb 2000\tsrc/a.ts\0", stderr: "" };
    };
  };
  const poison = "a" + String.fromCharCode(0x07) + "b" + String.fromCharCode(0x7f) + "c" + String.fromCharCode(0x9f) + " d"
    + String.fromCharCode(0x2028) + "e" + String.fromCharCode(0x202e) + "f" + String.fromCharCode(0x2029) + "g";
  const res2 = checkHugeDiff("spawn-glm", { cwd: "/nowhere", branch: "glm/x", base: "main" }, ctrl(poison) as typeof gitProbe);
  expect(res2.note).toBeDefined();
  expect(res2.note).toContain("a\\u0007b\\u007fc\\u009f d\\u2028e\\u202ef\\u2029g");
  expect([...res2.note].some((ch) => /[\p{Cc}\p{Cf}\u2028\u2029]/u.test(ch))).toBe(false);
});

test("checkHugeDiff: a BRANCH name carrying Unicode bidi/separator controls is printed escaped too — every repo-controlled field goes through the encoder (ratchet)", () => {
  const lsOut = "100644 blob aa 16000000\tgraphify-out/graph.json\0" + "100644 blob bb 2000\tsrc/a.ts\0";
  let call = 0;
  const probe = () => {
    call++;
    if (call === 1) return { code: 0, stdout: "0123456789abcdef0123456789abcdef01234567\n", stderr: "" };
    if (call === 2) return { code: 0, stdout: "graphify-out/graph.json\0src/a.ts\0", stderr: "" };
    return { code: 0, stdout: lsOut, stderr: "" };
  };
  const poison = "glm/x" + String.fromCharCode(0x202e) + "y" + String.fromCharCode(0x2028) + "z";
  const res = checkHugeDiff("spawn-glm", { cwd: "/nowhere", branch: poison, base: "main" }, probe as typeof gitProbe);
  expect(res.note).toBeDefined();
  expect(res.note).toContain("glm/x\\u202ey\\u2028z");
  expect([...res.note!].some((ch) => /[\p{Cc}\p{Cf}\u2028\u2029]/u.test(ch))).toBe(false);
});

test("resolveDefaultBranch: the lib.sh order — origin/HEAD, then LOCAL main/master, then init.defaultBranch, then remote-tracking fallbacks, then \"main\" — every non-terminal return is a ref that RESOLVES", () => {
  const rows: { name: string; calls: Record<string, { code: number; stdout: string }>; expect: string }[] = [
    {
      name: "origin/HEAD wins; the stripped name verifies as a LOCAL branch -> bare name (himmel's own shape)",
      calls: {
        "symbolic-ref --quiet --short refs/remotes/origin/HEAD": { code: 0, stdout: "origin/master\n" },
        "rev-parse --verify --quiet refs/heads/master": { code: 0, stdout: "" },
      },
      expect: "master",
    },
    {
      name: "origin/HEAD wins but NO local branch of that name -> the REMOTE-TRACKING ref, qualified",
      calls: {
        "symbolic-ref --quiet --short refs/remotes/origin/HEAD": { code: 0, stdout: "origin/master\n" },
        "rev-parse --verify --quiet refs/remotes/origin/master": { code: 0, stdout: "" },
      },
      expect: "origin/master",
    },
    {
      name: "origin/HEAD dangling (target ref gone) falls through to the local arms",
      calls: {
        "symbolic-ref --quiet --short refs/remotes/origin/HEAD": { code: 0, stdout: "origin/master\n" },
        "rev-parse --verify --quiet refs/heads/main": { code: 0, stdout: "" },
      },
      expect: "main",
    },
    {
      name: "BOTH local main and master exist -> main (documented tie-break)",
      calls: {
        "rev-parse --verify --quiet refs/heads/main": { code: 0, stdout: "" },
        "rev-parse --verify --quiet refs/heads/master": { code: 0, stdout: "" },
      },
      expect: "main",
    },
    {
      name: "only master exists locally -> master (a master-default repo is the R2a case)",
      calls: { "rev-parse --verify --quiet refs/heads/master": { code: 0, stdout: "" } },
      expect: "master",
    },
    {
      name: "a LOCAL master outranks a REMOTE origin/main — remote-tracking fallbacks are a SEPARATE, LAST phase",
      calls: {
        "rev-parse --verify --quiet refs/heads/master": { code: 0, stdout: "" },
        "rev-parse --verify --quiet refs/remotes/origin/main": { code: 0, stdout: "" },
      },
      expect: "master",
    },
    {
      name: "init.defaultBranch=trunk with a LOCAL trunk outranks a stale origin/main — config before remote fallbacks",
      calls: {
        "config init.defaultBranch": { code: 0, stdout: "trunk\n" },
        "rev-parse --verify --quiet refs/heads/trunk": { code: 0, stdout: "" },
        "rev-parse --verify --quiet refs/remotes/origin/main": { code: 0, stdout: "" },
      },
      expect: "trunk",
    },
    {
      name: "NO origin/HEAD and no local main, but remote-tracking origin/main -> qualified ref",
      calls: { "rev-parse --verify --quiet refs/remotes/origin/main": { code: 0, stdout: "" } },
      expect: "origin/main",
    },
    {
      name: "neither local branch -> init.defaultBranch naming a LOCAL branch -> bare name",
      calls: {
        "config init.defaultBranch": { code: 0, stdout: "trunk\n" },
        "rev-parse --verify --quiet refs/heads/trunk": { code: 0, stdout: "" },
      },
      expect: "trunk",
    },
    {
      name: "init.defaultBranch naming only a REMOTE-TRACKING branch -> qualified ref",
      calls: {
        "config init.defaultBranch": { code: 0, stdout: "trunk\n" },
        "rev-parse --verify --quiet refs/remotes/origin/trunk": { code: 0, stdout: "" },
      },
      expect: "origin/trunk",
    },
    {
      name: "init.defaultBranch naming a ref that exists NOWHERE falls through (the name was assumed, not resolved)",
      calls: { "config init.defaultBranch": { code: 0, stdout: "trunk\n" } },
      expect: "main",
    },
    {
      name: "config arm present but EMPTY falls through (git config can hold an empty value)",
      calls: { "config init.defaultBranch": { code: 0, stdout: "\n" } },
      expect: "main",
    },
    {
      name: "nothing resolves -> lib.sh's documented \"main\" fallback (the merge-base probe fails open on it)",
      calls: {},
      expect: "main",
    },
  ];
  for (const row of rows) {
    const probe = (args: string[]) => row.calls[args.join(" ")] ?? { code: 1, stdout: "", stderr: "" };
    expect(resolveDefaultBranch(probe as typeof gitProbe, "/nowhere")).toBe(row.expect);
  }
});

const HAS_GRAPHIFY_FIXTURE = existsSync(resolve("graphify-out/graph.json"));
if (!HAS_GRAPHIFY_FIXTURE) {
  console.warn(
    "[huge-diff-guard.test] SKIP all (REAL GIT) cases: graphify-out/graph.json not found at the repo root " +
      "— this tree legitimately lacks the private-only graphify-out/ artifact (PRIVATE_PATHS exclusion). " +
      "Not a failure; re-run from a checkout that carries it (any operator machine) to exercise these cases.",
  );
}

function makeGraphRepo(defaultBranch = "main"): { repo: string; git: (args: string[]) => { code: number; stdout: string; stderr: string } } {
  const repo = mkdtempSync(join(tmpdir(), "hugediff-"));
  const git = (args: string[]) => {
    const r = Bun.spawnSync(["git", "-c", "user.email=t@t", "-c", "user.name=t", ...args], { cwd: repo, stdout: "pipe", stderr: "pipe" });
    return { code: r.exitCode ?? -1, stdout: r.stdout.toString(), stderr: r.stderr.toString() };
  };
  git(["init", "-b", defaultBranch]);
  mkdirSync(join(repo, "graphify-out"), { recursive: true });
  copyFileSync(resolve("graphify-out/graph.json"), join(repo, "graphify-out", "graph.json"));
  copyFileSync(resolve(".gitattributes"), join(repo, ".gitattributes"));
  git(["add", "."]);
  git(["commit", "-m", "seed: shipped graph artifact + shipped .gitattributes"]);
  return { repo, git };
}

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT, shipped artifacts): a branch that regenerates graph.json gets a warning NAMING the path and its share", () => {
  const { repo, git } = makeGraphRepo();
  try {
    git(["checkout", "-b", "feat/graph-refresh"]);
    appendFileSync(join(repo, "graphify-out", "graph.json"), `,\n  {"regenerated": "${"x".repeat(8192)}"}`);
    writeFileSync(join(repo, "src-touched.ts"), "export const touched = true;\n");
    git(["add", "."]);
    git(["commit", "-m", "regen graph + one source file"]);
    const res = checkHugeDiff("spawn-claudex", { cwd: repo, branch: "feat/graph-refresh" });
    expect(res.note).toBeDefined();
    expect(res.note).toContain("spawn-claudex");
    expect(res.note).toContain("graphify-out/graph.json");
    expect(res.note).toContain("feat/graph-refresh");
    expect(res.note).toMatch(/[0-9]+\.[0-9]% of the/);
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT, shipped artifacts): the .gitattributes -diff entry makes `git diff --stat main...branch` report graph.json as Bin, not a line count (PR #1686 verification)", () => {
  const { repo, git } = makeGraphRepo();
  try {
    git(["checkout", "-b", "feat/graph-refresh"]);
    appendFileSync(join(repo, "graphify-out", "graph.json"), `,\n  {"regenerated": "${"x".repeat(8192)}"}`);
    git(["add", "."]);
    git(["commit", "-m", "regen graph"]);
    const stat = git(["diff", "--stat", "main...feat/graph-refresh"]).stdout;
    expect(stat).toMatch(/graphify-out\/graph\.json \| Bin/);
    expect(stat).not.toMatch(/graphify-out\/graph\.json \| \d+ [+-]/);
    const numstat = git(["diff", "--numstat", "main...feat/graph-refresh"]).stdout;
    expect(numstat).toMatch(/^-\t-\tgraphify-out\/graph\.json$/m);
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): a normal small-file branch produces NO warning", () => {
  const { repo, git } = makeGraphRepo();
  try {
    git(["checkout", "-b", "feat/normal"]);
    writeFileSync(join(repo, "a.ts"), "export const a = 1;\n");
    writeFileSync(join(repo, "b.md"), "# b\n");
    git(["add", "."]);
    git(["commit", "-m", "normal work"]);
    expect(checkHugeDiff("spawn-glm", { cwd: repo, branch: "feat/normal" })).toEqual({});
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): three-dot semantics — main's post-branch commits do NOT enter the probe (two-dot would report them as branch deletions)", () => {
  const { repo, git } = makeGraphRepo();
  try {
    git(["checkout", "-b", "feat/off-old-main"]);
    writeFileSync(join(repo, "branch-file.txt"), "on the branch\n");
    git(["add", "."]);
    git(["commit", "-m", "branch work"]);
    git(["checkout", "main"]);
    writeFileSync(join(repo, "main-moved-on.txt"), "landed on main after the branch point\n");
    git(["add", "."]);
    git(["commit", "-m", "main moved on"]);
    const res = changedPathBytes(gitProbe, repo, "main", "feat/off-old-main");
    expect(res.ok).toBe(true);
    if (res.ok) expect(res.paths.map((p) => p.path)).toEqual(["branch-file.txt"]);
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): main's post-fork growth of a path the branch only lightly touched is NOT attributed to the branch (names and sizes share ONE revision pair)", () => {
  const { repo, git } = makeGraphRepo();
  try {
    mkdirSync(join(repo, "docs"), { recursive: true });
    writeFileSync(join(repo, "docs/report.md"), "small seed\n");
    git(["add", "."]);
    git(["commit", "-m", "seed small report"]);
    git(["checkout", "-b", "feat/off-old-main"]);
    writeFileSync(join(repo, "docs/report.md"), "small branch tweak\n");
    mkdirSync(join(repo, "src"), { recursive: true });
    writeFileSync(join(repo, "src/branch.ts"), "export const b = 1;\n");
    git(["add", "."]);
    git(["commit", "-m", "branch work"]);
    git(["checkout", "main"]);
    appendFileSync(join(repo, "docs/report.md"), "x".repeat(3 * 1024 * 1024));
    git(["add", "."]);
    git(["commit", "-m", "main grows report post-fork"]);
    expect(checkHugeDiff("spawn-glm", { cwd: repo, branch: "feat/off-old-main" })).toEqual({});
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): mirror — a large artifact dominating the BRANCH is still reported while main has also moved", () => {
  const { repo, git } = makeGraphRepo();
  try {
    git(["checkout", "-b", "feat/graph-refresh"]);
    appendFileSync(join(repo, "graphify-out", "graph.json"), `,\n  {"regenerated": "${"x".repeat(2 * 1024 * 1024)}"}`);
    writeFileSync(join(repo, "src-touched.ts"), "export const touched = true;\n");
    git(["add", "."]);
    git(["commit", "-m", "regen graph + one source file"]);
    git(["checkout", "main"]);
    writeFileSync(join(repo, "main-moved-on.txt"), "landed on main after the branch point\n");
    git(["add", "."]);
    git(["commit", "-m", "main moved on"]);
    const res = checkHugeDiff("spawn-claudex", { cwd: repo, branch: "feat/graph-refresh" });
    expect(res.note).toBeDefined();
    expect(res.note).toContain("graphify-out/graph.json");
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): a huge blob at the MERGE-BASE that main's tip no longer carries still warns (the deletion side IS the ingest hazard)", () => {
  const { repo, git } = makeGraphRepo();
  try {
    git(["checkout", "-b", "feat/drop-artifact"]);
    git(["rm", "-q", "graphify-out/graph.json"]);
    writeFileSync(join(repo, "src-touched.ts"), "export const touched = true;\n");
    git(["add", "."]);
    git(["commit", "-m", "drop artifact + one source file"]);
    git(["checkout", "main"]);
    writeFileSync(join(repo, "graphify-out", "graph.json"), "{}\n");
    git(["add", "."]);
    git(["commit", "-m", "main shrinks artifact post-fork"]);
    const res = checkHugeDiff("spawn-glm", { cwd: repo, branch: "feat/drop-artifact" });
    expect(res.note).toBeDefined();
    expect(res.note).toContain("graphify-out/graph.json");
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): a changed path with LEADING whitespace resolves to ITS size — the lookup key is the verbatim path", () => {
  const { repo, git } = makeGraphRepo();
  try {
    git(["checkout", "-b", "feat/weird-name"]);
    writeFileSync(join(repo, "  spaced-name.ts"), "x".repeat(2 * 1024 * 1024 + 100));
    writeFileSync(join(repo, "src-touched.ts"), "export const touched = true;\n");
    git(["add", "."]);
    git(["commit", "-m", "add leading-space file"]);
    const res = changedPathBytes(gitProbe, repo, "main", "feat/weird-name");
    expect(res.ok).toBe(true);
    if (res.ok) {
      const weird = res.paths.find((p) => p.path.includes("spaced-name"));
      expect(weird?.path).toBe("  spaced-name.ts");
      expect(weird?.bytes).toBeGreaterThanOrEqual(HUGE_DIFF_MIN_BYTES);
    }
    const check = checkHugeDiff("spawn-glm", { cwd: repo, branch: "feat/weird-name" });
    expect(check.note).toContain("  spaced-name.ts");
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): a real probe against a missing base ref fails open silently", () => {
  const { repo } = makeGraphRepo();
  try {
    expect(checkHugeDiff("spawn-glm", { cwd: repo, branch: "main", base: "no-such-base" })).toEqual({});
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): a repo whose default branch is master still warns — the base is RESOLVED, not hard-coded", () => {
  const { repo, git } = makeGraphRepo("master");
  try {
    git(["checkout", "-b", "feat/graph-refresh"]);
    appendFileSync(join(repo, "graphify-out", "graph.json"), `,\n  {"regenerated": "${"x".repeat(2 * 1024 * 1024)}"}`);
    writeFileSync(join(repo, "src-touched.ts"), "export const touched = true;\n");
    git(["add", "."]);
    git(["commit", "-m", "regen graph + one source file"]);
    const res = checkHugeDiff("spawn-claudex", { cwd: repo, branch: "feat/graph-refresh" });
    expect(res.note).toBeDefined();
    expect(res.note).toContain("master...feat/graph-refresh");
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): a repo whose default branch exists ONLY as remote-tracking (origin/HEAD set, no local master) still warns — the base is a ref that RESOLVES", () => {
  const { repo, git } = makeGraphRepo("master");
  try {
    git(["checkout", "-b", "feat/graph-refresh"]);
    appendFileSync(join(repo, "graphify-out", "graph.json"), `,\n  {"regenerated": "${"x".repeat(2 * 1024 * 1024)}"}`);
    writeFileSync(join(repo, "src-touched.ts"), "export const touched = true;\n");
    git(["add", "."]);
    git(["commit", "-m", "regen graph + one source file"]);
    git(["update-ref", "refs/remotes/origin/master", "master"]);
    git(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/master"]);
    git(["branch", "-D", "master"]);
    const res = checkHugeDiff("spawn-claudex", { cwd: repo, branch: "feat/graph-refresh" });
    expect(res.note).toBeDefined();
    expect(res.note).toContain("origin/master...feat/graph-refresh");
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): a repo where NO base resolves (no origin/HEAD, no main, no master, empty init.defaultBranch) stays SILENT — no throw", () => {
  const { repo, git } = makeGraphRepo("trunk");
  try {
    git(["config", "init.defaultBranch", ""]);
    git(["checkout", "-b", "feat/graph-refresh"]);
    appendFileSync(join(repo, "graphify-out", "graph.json"), `,\n  {"regenerated": "${"x".repeat(2 * 1024 * 1024)}"}`);
    git(["add", "."]);
    git(["commit", "-m", "regen graph"]);
    expect(checkHugeDiff("spawn-glm", { cwd: repo, branch: "feat/graph-refresh" })).toEqual({});
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): every `git diff` command the warning PRINTS uses the three-dot form the guard computed — never two-dot", () => {
  const { repo, git } = makeGraphRepo();
  try {
    git(["checkout", "-b", "feat/graph-refresh"]);
    appendFileSync(join(repo, "graphify-out", "graph.json"), `,\n  {"regenerated": "${"x".repeat(2 * 1024 * 1024)}"}`);
    writeFileSync(join(repo, "src-touched.ts"), "export const touched = true;\n");
    git(["add", "."]);
    git(["commit", "-m", "regen graph + one source file"]);
    const res = checkHugeDiff("spawn-glm", { cwd: repo, branch: "feat/graph-refresh" });
    expect(res.note).toBeDefined();
    const commands = res.note!.match(/git diff [^`]+`/g) ?? [];
    expect(commands.length).toBeGreaterThan(0);
    for (const c of commands) expect(c).toContain("...");
    expect(res.note).toContain("main...feat/graph-refresh");
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): a 1 MiB file among sub-MiB siblings does NOT warn — padded sizes must weigh their true bytes", () => {
  const { repo, git } = makeGraphRepo();
  try {
    git(["checkout", "-b", "feat/big-plus-small"]);
    writeFileSync(join(repo, "big-asset.bin"), "y".repeat(1024 * 1024 + 100));
    for (let i = 0; i < 10; i++) writeFileSync(join(repo, `src-${i}.ts`), "z".repeat(95_000));
    git(["add", "."]);
    git(["commit", "-m", "one big asset plus ordinary work"]);
    expect(checkHugeDiff("spawn-glm", { cwd: repo, branch: "feat/big-plus-small" })).toEqual({});
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): the changed-path set is INDEPENDENT of diff.renames — a rename weighs BOTH sides' paths, deterministically", () => {
  const { repo, git } = makeGraphRepo();
  try {
    git(["checkout", "-b", "feat/rename-artifact"]);
    git(["mv", "graphify-out/graph.json", "graphify-out/graph2.json"]);
    writeFileSync(join(repo, "src-touched.ts"), "export const touched = true;\n");
    git(["add", "."]);
    git(["commit", "-m", "rename the tracked artifact + one source file"]);
    git(["config", "diff.renames", "true"]);
    const on = changedPathBytes(gitProbe, repo, "main", "feat/rename-artifact");
    git(["config", "diff.renames", "false"]);
    const off = changedPathBytes(gitProbe, repo, "main", "feat/rename-artifact");
    expect(on).toEqual(off);
    if (on.ok && off.ok) {
      expect([...on.paths.map((p) => p.path)].sort()).toEqual(["graphify-out/graph.json", "graphify-out/graph2.json", "src-touched.ts"]);
      const oldSide = on.paths.find((p) => p.path === "graphify-out/graph.json");
      expect(oldSide?.bytes ?? 0).toBeGreaterThanOrEqual(HUGE_DIFF_MIN_BYTES);
    }
    const noticed = checkHugeDiff("spawn-glm", { cwd: repo, branch: "feat/rename-artifact" });
    expect(noticed.note).toBeDefined();
    expect(noticed.note).toContain("graphify-out/graph.json -> graphify-out/graph2.json");
    git(["config", "diff.renames", "true"]);
    expect(checkHugeDiff("spawn-glm", { cwd: repo, branch: "feat/rename-artifact" })).toEqual({});
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): an un-attributed large text rename under diff.renames=false is NOTICED — the guard models the dump the worker will ingest", () => {
  const { repo, git } = makeGraphRepo();
  try {
    git(["checkout", "-b", "feat/move-artifact"]);
    git(["mv", "graphify-out/graph.json", "graphify-out/graph2.json"]);
    appendFileSync(join(repo, "graphify-out/graph2.json"), `,\n  {"moved": "${"x".repeat(4096)}"}`);
    writeFileSync(join(repo, "src-touched.ts"), "export const touched = true;\n");
    git(["add", "."]);
    git(["commit", "-m", "move + tweak the tracked artifact"]);
    git(["config", "diff.renames", "false"]);
    const res = checkHugeDiff("spawn-claudex", { cwd: repo, branch: "feat/move-artifact" });
    expect(res.note).toBeDefined();
    expect(res.note).toContain("spawn-claudex");
    expect(res.note).toContain("graphify-out/graph.json -> graphify-out/graph2.json");
    expect(res.note).toMatch(/[0-9]+\.[0-9]% of the/);
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test.skipIf(!HAS_GRAPHIFY_FIXTURE)("(REAL GIT): a branch NAME may legally carry Unicode bidi/separator controls — the warning escapes base and branch, not just the path", () => {
  const { repo, git } = makeGraphRepo();
  try {
    const poison = "feat/x" + String.fromCharCode(0x202e) + "y" + String.fromCharCode(0x2028) + "z";
    git(["branch", poison]);
    git(["checkout", poison]);
    appendFileSync(join(repo, "graphify-out/graph.json"), `,\n  {"regenerated": "${"x".repeat(2 * 1024 * 1024)}"}`);
    writeFileSync(join(repo, "src-touched.ts"), "export const touched = true;\n");
    git(["add", "."]);
    git(["commit", "-m", "regen graph + one source file"]);
    const res = checkHugeDiff("spawn-glm", { cwd: repo, branch: poison });
    expect(res.note).toBeDefined();
    expect(res.note).toContain("feat/x\\u202ey\\u2028z");
    expect([...res.note!].some((ch) => /[\p{Cc}\p{Cf}\u2028\u2029]/u.test(ch))).toBe(false);
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

const bigLines = (tag: string, n: number) => Array.from({ length: n }, (_, i) => `${tag}-line-${i}-${"x".repeat(40)}`).join("\n") + "\n";

const MOVE_LINES = 40_000;

function makeMoveRepo(movedContent: (old: string) => string): { repo: string; git: (args: string[]) => { code: number; stdout: string; stderr: string } } {
  const repo = mkdtempSync(join(tmpdir(), "hugediff-move-"));
  const git = (args: string[]) => {
    const r = Bun.spawnSync(["git", "-c", "user.email=t@t", "-c", "user.name=t", ...args], { cwd: repo, stdout: "pipe", stderr: "pipe" });
    return { code: r.exitCode ?? -1, stdout: r.stdout.toString(), stderr: r.stderr.toString() };
  };
  git(["init", "-b", "main"]);
  const old = bigLines("old", MOVE_LINES);
  writeFileSync(join(repo, "big-old.txt"), old);
  git(["add", "."]);
  git(["commit", "-m", "seed"]);
  git(["checkout", "-b", "feat/move"]);
  git(["rm", "-q", "big-old.txt"]);
  writeFileSync(join(repo, "big-new.txt"), movedContent(old));
  return { repo, git };
}

const rewritten = (keepRatio: number) => (old: string) => {
  const lines = old.split("\n");
  const keep = Math.floor(lines.length * keepRatio);
  return lines.map((l, i) => (i < keep || l === "" ? l : `new-${(i * 2654435761) % 1000000007}-${"y".repeat(30)}`)).join("\n");
};

const mostlyRewritten = rewritten(0.2);

test("(REAL GIT): a partial rename the worker's diff DOES attribute still prints its changed hunks and is NOTICED", () => {
  const { repo, git } = makeMoveRepo(rewritten(0.6));
  try {
    git(["add", "."]);
    git(["commit", "-m", "move + rewrite 45%"]);
    git(["config", "diff.renames", "true"]);
    expect(git(["diff", "--name-status", "main...feat/move"]).stdout).toMatch(/^R0[5-8]\d/m);
    const res = checkHugeDiff("spawn-claudex", { cwd: repo, branch: "feat/move" });
    expect(res.note).toBeDefined();
    expect(res.note).toContain("big-old.txt -> big-new.txt");
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

for (const renames of ["true", "false"]) {
  test(`(REAL GIT): a >1 MiB file moved below 50% similarity is NOTICED under diff.renames=${renames}`, () => {
    const { repo, git } = makeMoveRepo(mostlyRewritten);
    try {
      git(["add", "."]);
      git(["commit", "-m", "move + rewrite"]);
      git(["config", "diff.renames", renames]);
      expect(git(["diff", "--name-status", "main...feat/move"]).stdout).not.toMatch(/^R/m);
      const res = checkHugeDiff("spawn-claudex", { cwd: repo, branch: "feat/move" });
      expect(res.note).toBeDefined();
      expect(res.note).toContain("big-old.txt -> big-new.txt");
    } finally { rmQuiet(repo); }
  }, GIT_TEST_TIMEOUT_MS);
}

test("(REAL GIT): rename-limit exhaustion leaves the move un-attributed and the guard NOTICES it", () => {
  const { repo, git } = makeMoveRepo((old) => old.replace(/^old-line-1\d{3}-/gm, "chg-line-"));
  try {
    writeFileSync(join(repo, "extra.txt"), "one more new file\n");
    git(["add", "."]);
    git(["commit", "-m", "move with a tweak + extra file"]);
    git(["config", "diff.renames", "true"]);
    git(["config", "diff.renameLimit", "1"]);
    expect(git(["diff", "--name-status", "main...feat/move"]).stdout).not.toMatch(/^R/m);
    const res = checkHugeDiff("spawn-glm", { cwd: repo, branch: "feat/move" });
    expect(res.note).toBeDefined();
    expect(res.note).toContain("big-old.txt -> big-new.txt");
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test("(REAL GIT): a clean 100% rename the worker's diff attributes stays SILENT", () => {
  const { repo, git } = makeMoveRepo((old) => old);
  try {
    git(["add", "."]);
    git(["commit", "-m", "pure move"]);
    git(["config", "diff.renames", "true"]);
    expect(git(["diff", "--name-status", "main...feat/move"]).stdout).toMatch(/^R100/m);
    expect(checkHugeDiff("spawn-claudex", { cwd: repo, branch: "feat/move" })).toEqual({});
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

test("(REAL GIT): a normal small diff stays SILENT and a git error stays fail-open", () => {
  const { repo, git } = makeMoveRepo((old) => old);
  try {
    git(["reset", "-q", "--hard", "main"]);
    rmQuiet(join(repo, "big-new.txt"));
    writeFileSync(join(repo, "small.txt"), "tiny\n");
    git(["add", "."]);
    git(["commit", "-m", "small"]);
    expect(checkHugeDiff("spawn-glm", { cwd: repo, branch: "feat/move", base: "main" })).toEqual({});
    expect(checkHugeDiff("spawn-glm", { cwd: repo, branch: "no-such-branch" })).toEqual({});
  } finally { rmQuiet(repo); }
}, GIT_TEST_TIMEOUT_MS);

function captureStderr<T>(fn: () => T): { out: T; lines: string[] } {
  const lines: string[] = [];
  const orig = console.error;
  console.error = (...a: unknown[]) => { lines.push(a.join(" ")); };
  try { return { out: fn(), lines }; } finally { console.error = orig; }
}

type ProbeResult = ReturnType<typeof gitProbe>;
const MB_SHA = "0123456789abcdef0123456789abcdef01234567\n";
const stubProbe = (over: { worker?: ProbeResult; loose?: ProbeResult; names?: string; ls?: string } = {}): typeof gitProbe =>
  (args) => {
    if (args[0] === "merge-base") return { code: 0, stdout: MB_SHA, stderr: "" };
    if (args[0] === "ls-tree") return { code: 0, stdout: over.ls ?? "", stderr: "" };
    if (args.includes("--name-only")) return { code: 0, stdout: over.names ?? "", stderr: "" };
    if (args.includes("-M1%")) return over.loose ?? { code: 0, stdout: "", stderr: "" };
    return over.worker ?? { code: 0, stdout: "", stderr: "" };
  };
const HUGE_LS = "100644 blob aa 16000000\tgraphify-out/graph.json\u0000100644 blob bb 2000\tsrc/a.ts\u0000";
const HUGE_NAMES = "graphify-out/graph.json\0src/a.ts\0";

function withSlowGit<T>(fn: (dir: string) => T): T {
  const dir = mkdtempSync(join(tmpdir(), "hdg-stub-"));
  const oldPath = process.env.PATH, oldT = process.env.HUGE_DIFF_PROBE_TIMEOUT_MS;
  try {
    writeFileSync(join(dir, "git"), "#!/bin/sh\nsleep 30\n", { mode: 0o755 });
    process.env.PATH = `${dir}:${oldPath}`;
    process.env.HUGE_DIFF_PROBE_TIMEOUT_MS = "300";
    return fn(dir);
  } finally {
    process.env.PATH = oldPath;
    if (oldT === undefined) delete process.env.HUGE_DIFF_PROBE_TIMEOUT_MS; else process.env.HUGE_DIFF_PROBE_TIMEOUT_MS = oldT;
    rmQuiet(dir);
  }
}

test("mergeRenamePairs at scale: thousands of pairs fold linearly and pass the rest through", () => {
  const n = 5000;
  const paths: { path: string; bytes: number }[] = [];
  const pairs: { oldPath: string; newPath: string }[] = [];
  for (let i = 0; i < n; i++) {
    paths.push({ path: `old/${i}`, bytes: 3 }, { path: `new/${i}`, bytes: 4 });
    pairs.push({ oldPath: `old/${i}`, newPath: `new/${i}` });
  }
  paths.push({ path: "keep.txt", bytes: 1 });
  const t0 = Date.now();
  const merged = mergeRenamePairs(paths, pairs);
  expect(Date.now() - t0).toBeLessThan(2000);
  expect(merged.length).toBe(n + 1);
  expect(merged[0]).toEqual({ path: "old/0 -> new/0", bytes: 7 });
  expect(merged[n]).toEqual({ path: "keep.txt", bytes: 1 });
});

test("gitProbe: a git that outlives the timeout is killed and reads as a nonzero timed-out result within the bound", () => {
  withSlowGit((dir) => {
    const t0 = Date.now();
    const r = gitProbe(["status"], dir);
    expect(Date.now() - t0).toBeLessThan(10_000);
    expect(r.code).not.toBe(0);
    expect(r.stderr).toContain("timed out");
  });
}, GIT_TEST_TIMEOUT_MS);

test("checkHugeDiff: a stub git that sleeps past the timeout fails open {} within the bound with exactly ONE timeout line (later probes short-circuit)", () => {
  withSlowGit((dir) => {
    const t0 = Date.now();
    const { out, lines } = captureStderr(() => checkHugeDiff("spawn-glm", { cwd: dir, branch: "b" }));
    expect(Date.now() - t0).toBeLessThan(5000);
    expect(out).toEqual({});
    expect(lines.length).toBe(1);
    expect(lines[0]).toContain("spawn-glm");
    expect(lines[0]).toContain("timed out");
  });
}, GIT_TEST_TIMEOUT_MS);

test("checkHugeDiff: a failed merge-base/diff probe logs exactly ONE fail-open line and still returns {}", () => {
  const { out, lines } = captureStderr(() =>
    checkHugeDiff("spawn-glm", { cwd: "/nowhere", branch: "b", base: "no-such-ref" }, () => ({ code: 128, stdout: "", stderr: "fatal: ambiguous argument" })));
  expect(out).toEqual({});
  expect(lines.length).toBe(1);
  expect(lines[0]).toContain("spawn-glm");
  expect(lines[0]).toContain("fail-open");
  expect(lines[0]).toContain("fatal: ambiguous argument");
});

test("checkHugeDiff: a THROWING probe logs exactly ONE fail-open line and returns {}", () => {
  const { out, lines } = captureStderr(() =>
    checkHugeDiff("spawn-glm", { cwd: "/nowhere", branch: "b" }, (() => { throw new Error("spawn ENOENT"); }) as typeof gitProbe));
  expect(out).toEqual({});
  expect(lines.length).toBe(1);
  expect(lines[0]).toContain("spawn ENOENT");
});

test("checkHugeDiff: the worker-probe failure falls back to the per-path verdict (still warns) and logs ONE line", () => {
  const probe = stubProbe({ names: HUGE_NAMES, ls: HUGE_LS, worker: { code: 129, stdout: "", stderr: "fatal: worker probe broke" } });
  const { out, lines } = captureStderr(() => checkHugeDiff("spawn-glm", { cwd: "/n", branch: "b", base: "main" }, probe));
  expect(out.note).toContain("graphify-out/graph.json");
  expect(lines.length).toBe(1);
  expect(lines[0]).toContain("worker");
  expect(lines[0]).toContain("fatal: worker probe broke");
});

test("checkHugeDiff: the loose-probe failure falls back to the attributed pairs (still warns) and logs ONE line", () => {
  const probe = stubProbe({
    names: HUGE_NAMES, ls: HUGE_LS,
    worker: { code: 0, stdout: "D\0graphify-out/graph.json\0A\0src/a.ts\0", stderr: "" },
    loose: { code: 129, stdout: "", stderr: "fatal: loose probe broke" },
  });
  const { out, lines } = captureStderr(() => checkHugeDiff("spawn-glm", { cwd: "/n", branch: "b", base: "main" }, probe));
  expect(out.note).toContain("graphify-out/graph.json");
  expect(lines.length).toBe(1);
  expect(lines[0]).toContain("loose");
  expect(lines[0]).toContain("fatal: loose probe broke");
});

test("checkHugeDiff: git's rename-limit overflow warning on the name-status probes logs exactly ONE line (not one per probe)", () => {
  const warn = "warning: exhaustive rename detection was skipped due to too many files.\nwarning: you may want to set your diff.renameLimit variable to at least 5001\n";
  const probe = stubProbe({
    names: HUGE_NAMES, ls: HUGE_LS,
    worker: { code: 0, stdout: "D\0graphify-out/graph.json\0A\0src/a.ts\0", stderr: warn },
    loose: { code: 0, stdout: "", stderr: warn },
  });
  const { out, lines } = captureStderr(() => checkHugeDiff("spawn-glm", { cwd: "/n", branch: "b", base: "main" }, probe));
  expect(out.note).toBeDefined();
  expect(lines.length).toBe(1);
  expect(lines[0]).toContain("rename");
});

test("checkHugeDiff: silent happy paths — a found hazard and a clean no-diff both log NOTHING", () => {
  const hazard = captureStderr(() => checkHugeDiff("spawn-glm", { cwd: "/n", branch: "b", base: "main" }, stubProbe({ names: HUGE_NAMES, ls: HUGE_LS })));
  expect(hazard.out.note).toBeDefined();
  expect(hazard.lines).toEqual([]);
  const clean = captureStderr(() => checkHugeDiff("spawn-glm", { cwd: "/n", branch: "b", base: "main" }, stubProbe()));
  expect(clean.out).toEqual({});
  expect(clean.lines).toEqual([]);
});

test("the predicate lives ONCE, in the shared module — both spawners import it, neither re-defines it (copy-paste drift: PR #1680, #1691)", () => {
  for (const f of ["scripts/telegram/spawn-claudex.ts"]) {
    const src = readFileSync(f, "utf8");
    expect(src).toContain('checkHugeDiff("spawn-');
    expect(src).toContain('from "./huge-diff-guard"');
    expect(src).not.toContain("function findDominatingPath");
    expect(src).not.toContain("function changedPathBytes");
  }
});
