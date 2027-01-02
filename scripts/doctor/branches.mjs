import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { git, lines, readJson, sumOfCode } from "./git.mjs";
import { changedFiles, mergeAll, reach, readGraph, readMain, readNames, readObjects, readPatches } from "./history.mjs";
import { pullRequests } from "./pulls.mjs";

const AT_ONCE = 200;
const FIXTURE = /^claude\/backup-\d+-lq-\d{8}T\d{6}Z-/;
const BRANCH_KEY = /(himmel|luna|salus)-\d+/i;
const NOT_COMPARED = { kind: "UNLANDED-LIVE", evidence: "git could not compare it with main, an object may be missing; look first" };
const started = Date.now();
const keyOf = (branch) => `${branch.name}\t${branch.tip}`;

function listRefs(prefix, strip) {
  return lines(git(["for-each-ref", `--format=%(refname:lstrip=${strip})%09%(objectname)`, prefix]).out).map((line) => {
    const [name, tip] = line.split("\t");
    return { name, tip };
  });
}

function worktrees() {
  const found = new Map();
  let at = "";
  for (const line of git(["worktree", "list", "--porcelain"]).out.split("\n")) {
    if (line.startsWith("worktree ")) at = line.slice(9);
    const branch = line.startsWith("branch refs/heads/") ? line.slice(18) : "";
    if (branch && !found.has(branch)) found.set(branch, at);
  }
  return found;
}

function openMemory(base, kind) {
  const mark = sumOfCode(path.dirname(fileURLToPath(import.meta.url)));
  const home = process.env.HOME;
  if (process.env.UNLANDED_REMEMBER !== "1" || !home) return { keeps: false };
  const common = fs.realpathSync(git(["rev-parse", "--path-format=absolute", "--git-common-dir"]).out.trim());
  const id = createHash("sha1").update(`${common} ${base}`).digest("hex").slice(0, 16);
  const file = path.join(home, ".himmel/state/unlanded-work", `${id}.${kind}.json`);
  const old = readJson(file);
  return { ...(old?.mark === mark ? old : {}), mark, keeps: true, file };
}

function saveMemory({ keeps, file, ...memory }) {
  if (!keeps) return;
  const next = `${file}.${process.pid}`;
  try {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(next, JSON.stringify(memory), { mode: 0o600 });
    fs.renameSync(next, file);
  } catch (error) {
    process.stderr.write(`unlanded-work: the answers could not be kept: ${error.message}\n`);
  }
}

function pullsByBranch(list, baseName) {
  const found = new Map();
  for (const pull of list) {
    if (!found.has(pull.headRefName)) found.set(pull.headRefName, []);
    found.get(pull.headRefName).push(pull);
  }
  const merged = list.filter((pull) => pull.state === "MERGED" && pull.baseRefName === baseName && pull.headRefOid);
  return { of: (name) => found.get(name) ?? [], merged };
}

function mergedInside(graph, merged) {
  const number = new Map();
  for (const pull of merged) {
    const todo = [pull.headRefOid];
    while (todo.length) {
      const id = todo.pop();
      const commit = graph.commits.get(id);
      if (!commit || number.has(id)) continue;
      number.set(id, pull.number);
      todo.push(...commit.parents);
    }
  }
  return number;
}

function fromPulls(branch, pulls, inside, baseName) {
  const own = pulls.of(branch.name);
  const open = own.find((pull) => pull.state === "OPEN");
  if (open) return { kind: "ACTIVE", evidence: `open PR #${open.number}` };
  const merged = own.find((pull) => pull.state === "MERGED" && pull.headRefOid === branch.tip && pull.baseRefName === baseName);
  if (merged) return { kind: "LANDED-ELSEWHERE", evidence: `merged PR #${merged.number}` };
  if (inside.has(branch.tip)) return { kind: "LANDED-ELSEWHERE", evidence: `merged PR #${inside.get(branch.tip)} (ref tip is at or behind the PR head)` };
  const closed = own.filter((pull) => pull.state === "CLOSED" && pull.headRefOid === branch.tip).pop();
  return closed ? { closed: closed.number } : {};
}

function mainFacts(main) {
  const firstWithKey = new Map();
  const filesOfKey = new Map();
  const commitsOfFile = new Map();
  main.commits.forEach((commit, at) => {
    for (const key of commit.keys) {
      if (!firstWithKey.has(key)) firstWithKey.set(key, commit.short);
      if (!filesOfKey.has(key)) filesOfKey.set(key, new Set());
      for (const file of commit.files) filesOfKey.get(key).add(file);
    }
    for (const file of commit.files) {
      if (!commitsOfFile.has(file)) commitsOfFile.set(file, []);
      commitsOfFile.get(file).push(at);
    }
  });
  return { ...main, firstWithKey, filesOfKey, commitsOfFile, order: new Map(main.commits.map((commit, at) => [commit.id, at])) };
}

function commitsWithAll(main, files, before) {
  const lists = files.map((file) => main.commitsOfFile.get(file) ?? []).sort((a, b) => a.length - b.length);
  const rest = lists.slice(1).map((list) => new Set(list));
  return (lists[0] ?? []).filter((at) => at < before && rest.every((list) => list.has(at)));
}

const samePatch = (branch, commit) => branch.size > 0 && [...branch].every(([file, sum]) => commit.get(file) === sum);

async function landedAsPatch(conflicts, main) {
  const landed = new Map();
  const wanted = conflicts.map((branch) => ({ branch, commits: commitsWithAll(main, branch.files, main.order.get(branch.from)) })).filter(({ commits }) => commits.length);
  if (!wanted.length) return landed;
  const ofBranches = await readPatches([...new Set(wanted.map(({ branch }) => `${branch.tip} ${branch.from}`))]);
  const ofMain = await readPatches([...new Set(wanted.flatMap(({ commits }) => commits.map((at) => main.commits[at].id)))]);
  for (const { branch, commits } of wanted) {
    const own = ofBranches.get(branch.tip) ?? new Map();
    const at = commits.find((i) => samePatch(own, ofMain.get(main.commits[i].id) ?? new Map()));
    if (at !== undefined) landed.set(branch.tip, main.commits[at].id);
  }
  return landed;
}

function conflictVerdict(branch, main, landed, baseName) {
  if (landed) return { kind: "STALE", evidence: `patch-id matches commit ${landed.slice(0, 9)} on ${baseName}; probably landed there, compare before dropping` };
  const sha = main.firstWithKey.get(branch.key);
  if (!sha) return { kind: "STALE", evidence: `delta conflicts with main; no ${branch.key || "ticket"} commit on main` };
  const there = main.filesOfKey.get(branch.key);
  const missing = branch.files.filter((file) => !there.has(file)).sort().slice(0, 3);
  if (missing.length) return { kind: "UNLANDED-LIVE", evidence: `partial: ${branch.key} on main as ${sha} but no [${branch.key}] commit there touches ${missing.join(",")}` };
  return { kind: "STALE", evidence: `${branch.key} is on main as ${sha}, but this branch's content is not shown to be on main; look first` };
}

function mergeVerdict(branch, merge, main) {
  if (merge.tree === main.tree) return { kind: "LANDED-ELSEWHERE", evidence: "content already on main" };
  const sha = main.firstWithKey.get(branch.key);
  return { kind: "UNLANDED-LIVE", evidence: sha ? `partial: ${branch.key} on main as ${sha}` : "" };
}

function stillTrue(verdicts, fresh) {
  if (!fresh) return {};
  const files = new Set(fresh.flatMap((commit) => commit.files));
  const keys = new Set(fresh.flatMap((commit) => commit.keys));
  return Object.fromEntries(Object.entries(verdicts ?? {}).filter(([, kept]) => !keys.has(kept.key) && !kept.files.some((file) => files.has(file))));
}

async function judge(some, main, scan, verdicts) {
  const merges = await mergeAll(some.map((branch) => ({ ours: scan.base, theirs: branch.tip })));
  const landed = await landedAsPatch(some.filter((_, at) => merges[at] && !merges[at].clean), main);
  some.forEach((branch, at) => {
    if (!merges[at]) {
      verdicts[keyOf(branch)] = NOT_COMPARED;
      return;
    }
    const verdict = merges[at].clean ? mergeVerdict(branch, merges[at], main) : conflictVerdict(branch, main, landed.get(branch.tip), scan.baseName);
    verdicts[keyOf(branch)] = { ...verdict, key: branch.key, files: branch.files, from: branch.from };
  });
}

async function compare(open, scan, memory) {
  const main = mainFacts(readMain(scan.base, memory.main));
  main.tree = scan.objects.get(scan.base).tree;
  const verdicts = stillTrue(memory.verdicts, main.fresh);
  for (const branch of open) branch.from = [...branch.edge].filter((id) => main.order.has(id)).sort((a, b) => main.order.get(a) - main.order.get(b))[0];
  for (const branch of open) if (verdicts[keyOf(branch)]?.from !== branch.from) delete verdicts[keyOf(branch)];
  const joined = open.filter((branch) => branch.from && !verdicts[keyOf(branch)]);
  const names = await readNames(joined);
  for (const branch of joined) branch.files = names.get(branch.tip);
  const readable = joined.filter((branch) => branch.files);
  for (const branch of joined) if (!branch.files) verdicts[keyOf(branch)] = NOT_COMPARED;
  let done = 0;
  while (done < readable.length && !scan.overBudget()) {
    await judge(readable.slice(done, done + AT_ONCE), main, scan, verdicts);
    done += AT_ONCE;
  }
  if (memory.keeps) {
    const here = new Set(scan.branches.map(keyOf));
    memory.main = { base: main.base, commits: main.commits };
    memory.verdicts = Object.fromEntries(Object.entries(verdicts).filter(([key, kept]) => here.has(key) && kept !== NOT_COMPARED));
  }
  return { verdicts, late: done < readable.length };
}

function settle(branch, verdict, scan, alarms) {
  if (verdict) Object.assign(branch, { kind: verdict.kind, evidence: verdict.evidence, aged: verdict.kind === "UNLANDED-LIVE" && branch.age > scan.ageLimit });
  else if (!branch.from) {
    const cause = `no merge base with ${scan.baseRef} — unrelated history`;
    alarms.push(`SWEEP-ERROR ${branch.name} ${cause}`);
    Object.assign(branch, { kind: "UNLANDED-LIVE", evidence: `${cause}; could not compute a delta` });
    return;
  }
  if (branch.closed && (branch.kind === "UNLANDED-LIVE" || branch.kind === "STALE")) Object.assign(branch, { kind: "SUPERSEDED", aged: false, evidence: `head of closed PR #${branch.closed}, never merged` });
}

async function classify(scan, memory) {
  const alarms = [];
  const inside = mergedInside(scan.graph, scan.pulls.merged);
  for (const branch of scan.branches) {
    branch.key = (branch.name.match(BRANCH_KEY)?.[0] ?? "").toUpperCase();
    branch.age = Math.max(0, Math.floor((scan.now - branch.time) / 3600));
    if (scan.pulls.list) Object.assign(branch, fromPulls(branch, scan.pulls, inside, scan.baseName));
    if (!branch.kind && FIXTURE.test(branch.name)) Object.assign(branch, { kind: "FIXTURE", evidence: "lane-quality fixture branch, never meant to land" });
  }
  const open = scan.branches.filter((branch) => !branch.kind);
  const { verdicts, late } = open.length ? await compare(open, scan, memory) : { verdicts: {}, late: false };
  for (const branch of open) settle(branch, verdicts[keyOf(branch)], scan, alarms);
  return { late, alarms, rows: scan.branches.filter((branch) => branch.kind) };
}

function lostCandidates(scan, remote) {
  const local = new Map(scan.heads.map((ref) => [ref.name, ref.tip]));
  const elsewhere = scan.remotes.filter((ref) => ref.name !== "HEAD" && local.get(ref.name) !== ref.tip);
  const all = [...scan.heads.map((ref) => ({ ...ref, label: ref.name })), ...elsewhere.map((ref) => ({ ...ref, label: `${remote}/${ref.name}` }))].filter((ref) => ref.name !== scan.baseName);
  const picked = [];
  for (const ref of all) {
    const own = scan.pulls.of(ref.name);
    const merged = own.filter((pull) => pull.state === "MERGED" && pull.baseRefName === scan.baseName);
    if (merged.length && !scan.sound.has(keyOf(ref)) && !own.some((pull) => pull.state === "OPEN") && !merged.some((pull) => pull.headRefOid === ref.tip)) picked.push({ ...ref, pulls: merged });
  }
  return { all, picked };
}

function fetchMergedHeads(picked, remote) {
  const wanted = [...new Set(picked.flatMap((ref) => ref.pulls.map((pull) => pull.headRefOid)))].filter(Boolean);
  const missing = [...readObjects(wanted)].filter(([, found]) => !found.commit).map(([id]) => id);
  if (!missing.length) return;
  const seconds = Number(process.env.UNLANDED_FETCH_TIMEOUT || 30);
  git(["-c", "core.askPass=true", "-c", "credential.interactive=false", "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", remote, ...missing], { timeout: seconds * 1000 });
}

function tryPull(pull, ref, own, graph, objects, base) {
  const theirs = reach(graph, pull.headRefOid).seen;
  const count = [...own].filter((id) => !theirs.has(id)).length;
  const same = count === 0 || objects.get(ref.tip)?.tree === objects.get(pull.headRefOid).tree;
  return { number: pull.number, count, same, from: pull.headRefOid, ours: base, theirs: ref.tip };
}

const lostKey = (ref) => [ref.label, ref.tip, ...ref.pulls.map((pull) => `${pull.number}:${pull.headRefOid}`)].join("\t");

function stillLost(scan, picked) {
  const { base, seen = {} } = scan.lost;
  const changed = base && picked.some((ref) => seen[lostKey(ref)]) ? changedFiles(base, scan.base) : null;
  if (!changed) return {};
  return Object.fromEntries(picked.map((ref) => [lostKey(ref), seen[lostKey(ref)]]).filter(([, kept]) => kept && !kept.files.some((file) => changed.has(file))));
}

async function lostCommits(scan, picked) {
  const ids = [...new Set([scan.base, ...picked.flatMap((ref) => [ref.tip, ...ref.pulls.map((pull) => pull.headRefOid)])])].filter(Boolean);
  const objects = readObjects(ids);
  const has = (id) => Boolean(id && objects.get(id)?.commit);
  const graph = readGraph(ids.filter((id) => id !== scan.base && has(id)), scan.base, scan.brokenHeads);
  scan.brokenHeads = Object.fromEntries(graph.broken);
  for (const ref of picked) {
    const own = reach(graph, ref.tip).seen;
    ref.ahead = own.size;
    ref.tries = ref.pulls.filter((pull) => has(pull.headRefOid)).map((pull) => tryPull(pull, ref, own, graph, objects, scan.base));
  }
  const open = picked.filter((ref) => !ref.tries.some((found) => found.same)).flatMap((ref) => ref.tries);
  const answers = open.length ? await mergeAll(open) : [];
  const mainTree = objects.get(scan.base).tree;
  open.forEach((found, i) => (found.same = Boolean(answers[i]?.clean) && answers[i].tree === mainTree));
  const alarms = [];
  for (const ref of picked) {
    if (ref.tries.some((found) => found.same)) {
      scan.sound.add(keyOf(ref));
      continue;
    }
    const best = ref.tries.reduce((least, found) => (!least || found.count < least.count ? found : least), null);
    const unknown = ref.pulls.filter((pull) => !has(pull.headRefOid)).pop();
    if (best) alarms.push(`LOST-COMMITS ${ref.label} pr#${best.number} ahead=${best.count}`);
    else if (unknown && ref.ahead > 0) alarms.push(`SWEEP-ERROR ${ref.label} merged PR #${unknown.number} head is not present locally — cannot tell whether ${ref.ahead} commit(s) landed`);
    ref.alarm = best ? alarms.at(-1) : "";
  }
  const lost = picked.filter((ref) => ref.alarm);
  const names = await readNames(lost.flatMap((ref) => ref.tries.map(({ from }) => ({ tip: ref.tip, from }))));
  for (const ref of lost) if (names.has(ref.tip)) scan.lost.seen[lostKey(ref)] = { alarm: ref.alarm, files: names.get(ref.tip) };
  return alarms;
}

async function health(scan, remote, forgeAsked) {
  const alarms = [...scan.badAlarms];
  for (const branch of scan.branches) {
    if (scan.graph.broken.has(branch.tip)) alarms.push(`SWEEP-ERROR ${branch.name} git rev-list failed against ${scan.baseRef} — branch not classified`);
    else if (branch.edge.size === 0) alarms.push(`SWEEP-ERROR ${branch.name} no merge base with ${scan.baseRef} — unrelated history`);
  }
  if (!scan.pulls.list) {
    if (forgeAsked) alarms.push("SWEEP-ERROR (forge) PR listing unavailable (gh failed or timed out) — LOST-COMMITS check skipped");
    return alarms;
  }
  const { all, picked } = lostCandidates(scan, remote);
  const kept = stillLost(scan, picked);
  const open = picked.filter((ref) => !kept[lostKey(ref)]);
  scan.lost = { base: scan.base, seen: kept };
  if (open.length && !scan.overBudget()) fetchMergedHeads(open, remote);
  const total = scan.branches.length + all.length;
  alarms.push(...Object.values(kept).map(({ alarm }) => alarm));
  if (open.length && scan.overBudget()) alarms.push(`SWEEP-ERROR (sweep) partial: looked at ${total - open.length} of ${total}`);
  else if (open.length) alarms.push(...(await lostCommits(scan, open)));
  return alarms;
}

function newScan({ baseRef, ageLimit }) {
  const base = git(["rev-parse", "--verify", "-q", `${baseRef}^{commit}`]).out.trim();
  const slash = baseRef.indexOf("/");
  const isRemote = slash > 0 && git(["rev-parse", "--verify", "-q", `refs/remotes/${baseRef}`]).ok;
  const text = process.env.UNLANDED_BUDGET_SECS ?? "";
  let seconds = null;
  if (/^\d+$/.test(text)) seconds = Number(text);
  return {
    base,
    baseRef,
    baseName: isRemote ? baseRef.slice(slash + 1) : baseRef,
    remote: isRemote ? baseRef.slice(0, slash) : "origin",
    ageLimit,
    now: Math.floor(started / 1000),
    budgeted: seconds !== null,
    overBudget: () => seconds !== null && Date.now() - started >= seconds * 1000,
    badAlarms: [],
  };
}

function readBranches(scan, merged) {
  scan.objects = readObjects([...new Set([scan.base, ...scan.heads.map((ref) => ref.tip), ...merged])]);
  const readable = scan.heads.filter((ref) => {
    const found = scan.objects.get(ref.tip);
    if (!found.commit) scan.badAlarms.push(`SWEEP-ERROR ${ref.name} its commit cannot be read — branch not classified`);
    else if (!found.tree) scan.badAlarms.push(`SWEEP-ERROR ${ref.name} its tree cannot be read — branch not classified`);
    return found.commit && found.tree;
  });
  scan.graph = readGraph([...new Set([...readable.map((ref) => ref.tip), ...merged.filter((id) => scan.objects.get(id).commit)])], scan.base, scan.brokenTips);
  scan.brokenTips = Object.fromEntries(scan.graph.broken);
  scan.branches = [];
  for (const ref of readable) {
    const { seen, edge } = reach(scan.graph, ref.tip);
    const time = scan.graph.commits.get(ref.tip)?.time ?? scan.now;
    if (seen.size > 0 || scan.graph.broken.has(ref.tip)) scan.branches.push({ ...ref, edge, time, ahead: seen.size });
  }
}

function nothingYet(scan) {
  const count = lines(git(["for-each-ref", "--no-merged", scan.base, "--format=%(refname)", "refs/heads/"]).out).length;
  return { partial: [0, count], rows: [], alarms: [`SWEEP-ERROR (sweep) partial: looked at 0 of ${count}`] };
}

export async function scanBranches(options) {
  const scan = newScan(options);
  const memory = openMemory(scan.baseRef, options.health ? "health" : "branches");
  scan.heads = listRefs("refs/heads/", 2);
  scan.remotes = options.health ? listRefs(`refs/remotes/${scan.remote}/`, 3) : [];
  let list = null;
  if (options.forge) {
    const answer = await pullRequests([...scan.heads, ...scan.remotes], memory, scan.now, scan.overBudget);
    if (!answer.failed) {
      saveMemory(memory);
      if (answer.partial) return nothingYet(scan);
      list = answer.list;
    }
    scan.heads = listRefs("refs/heads/", 2);
  }
  if (scan.overBudget()) return nothingYet(scan);
  scan.pulls = { ...pullsByBranch(list ?? [], scan.baseName), list };
  scan.brokenTips = memory.brokenTips ?? {};
  readBranches(scan, options.health ? [] : scan.pulls.merged.map((pull) => pull.headRefOid));
  memory.brokenTips = scan.brokenTips;
  if (options.health) {
    scan.sound = new Set(memory.sound ?? []);
    scan.brokenHeads = memory.brokenHeads ?? {};
    scan.lost = memory.lost ?? {};
    const alarms = await health(scan, scan.remote, options.forge);
    const here = new Set([...scan.heads, ...scan.remotes].map(keyOf));
    memory.sound = [...scan.sound].filter((key) => here.has(key));
    memory.brokenHeads = scan.brokenHeads;
    memory.lost = scan.lost;
    saveMemory(memory);
    return { rows: [], alarms };
  }
  if (scan.budgeted) scan.branches.sort((a, b) => a.time - b.time);
  scan.branches = scan.branches.filter((branch) => !scan.graph.broken.has(branch.tip));
  const answer = await classify(scan, memory);
  saveMemory(memory);
  const trees = worktrees();
  for (const row of answer.rows) row.worktree = trees.get(row.name) ?? "";
  return { ...answer, partial: answer.late ? [answer.rows.length, scan.branches.length] : null };
}

export const topOfRepository = () => git(["rev-parse", "--show-toplevel"]).out.trim();
export const resolves = (ref) => git(["rev-parse", "--verify", "-q", `${ref}^{commit}`]).ok;
export const gitIsNewEnough = () => {
  const [, major, minor] = git(["--version"]).out.match(/(\d+)\.(\d+)/) ?? [0, 0, 0];
  return Number(major) > 2 || (Number(major) === 2 && Number(minor) >= 40);
};
