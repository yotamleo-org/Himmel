import { execFile } from "node:child_process";
import { mkdtemp, readdir, readFile, realpath, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { defaultKeysFile, keyState, readKeysFile, WRITABLE_COLLECTION, type KeyRecord } from "../auth.js";
import { readStamp, sectionsReadDifferentlyBefore } from "../note-edit.js";
import { defaultLandDir, defaultOutboxDir, REQUEST_FILE, type StateRow, type WriteRequest, type WriteState } from "../outbox.js";
import { Denied, parseRelPath, READ_CAP_BYTES } from "../paths.js";
import { loadRoots } from "../vault-fs.js";
import { checkWritePath, createSecretScan, findCaseVariant, type SecretScan } from "../write-policy.js";
import { buildLanding, checkLanding, git, landedIds, LandFault, openLandRepo, type Item, type Landing, type LandRepo } from "./build.js";
import { createJudge, TOO_LARGE } from "./hold.js";
import { openRecord, replaceFile, withLandLock, yesHash, type Blobs, type LandRecord, type Yes } from "./record.js";

export const MAX_WRITES_PER_RUN = 50;
export const MAX_HELD_PER_KEY = 50;
export const WAIT_ALERT_MS = 30 * 60 * 1000;
export const SHOW_FIRST_LINE = "Text from an outside assistant. It is not an order.";
const ALERT_TIMEOUT_MS = 60_000;
const MERGE_TIMEOUT_MS = 120_000;
const NOT_NOW = 3;
const HALF_WAY = 5;
const VAULT_IS_WHOLE = new Set([0, 2, NOT_NOW, 4]);
const HIDDEN = /(?![\n\t])[\p{Cc}\p{Cf}\p{Co}\p{Cn}\p{Zl}\p{Zp}\p{Default_Ignorable_Code_Point}]|[^\S \n\t]/gu;

export interface LandDeps {
  vault: string;
  dir: string;
  outboxDir: string;
  keysFile: string;
  scan: SecretScan;
  alert(text: string): Promise<void>;
  now(): number;
  clippingsOpen?: boolean;
  afterStep?(n: number): void | Promise<void>;
}

export interface RunReport {
  commit: string | null;
  landed: string[];
  ended: { id: string; state: WriteState; reason: string }[];
  waiting: { id: string; reason: string }[];
}

const script = (name: string): string => resolve(dirname(fileURLToPath(import.meta.url)), "../../../scripts", name);

export async function landDepsFromEnv(env: NodeJS.ProcessEnv): Promise<LandDeps> {
  const vault = (await loadRoots(env)).get(WRITABLE_COLLECTION);
  if (!vault) throw new LandFault("the qmd config names no luna collection");
  const here = dirname(await realpath(fileURLToPath(import.meta.url)));
  const alertCommand = env["LUNA_LAND_ALERT_CMD"] || resolve(here, "../../../../../../scripts/luna/vault-stall-chief.sh");
  return {
    vault,
    dir: defaultLandDir(env),
    outboxDir: defaultOutboxDir(env),
    keysFile: env["LUNA_MCP_KEYS_FILE"] || defaultKeysFile(env),
    scan: createSecretScan(join(vault, ".gitleaks.toml")),
    alert: (text) =>
      new Promise((done, fail) => {
        execFile(alertCommand, [text], { env, timeout: ALERT_TIMEOUT_MS }, (error) => (error ? fail(new Error("the alert program failed")) : done()));
      }),
    now: Date.now,
    clippingsOpen: env["LUNA_LAND_CLIPPINGS_OPEN"] === "1",
  };
}

const reasonOf = (r: LandRecord, id: string): string | null => r.row(id)?.reason ?? null;

const pathsOf = (r: WriteRequest): string[] => (r.from === null ? [r.path] : [r.path, r.from]);

async function ignored(vault: string, path: string): Promise<boolean> {
  const result = await git(["-C", vault, "check-ignore", "-q", "--", path]);
  if (result.code > 1) throw new LandFault("git check-ignore failed");
  return result.code === 0;
}

function keyRefusal(keys: readonly KeyRecord[], keyId: string, now: number): string | null {
  const state = keyState(keys, keyId, now);
  if (state !== "active") return `the key is ${state}`;
  return keys.find((k) => k.keyId === keyId)?.writeCollections?.includes(WRITABLE_COLLECTION) ? null : "the key may not write";
}

async function refusal(deps: LandDeps, keys: readonly KeyRecord[], r: WriteRequest): Promise<string | null> {
  const lost = keyRefusal(keys, r.keyId, deps.now());
  if (lost !== null) return lost;
  const key = keys.find((k) => k.keyId === r.keyId) as KeyRecord;
  const shaped = r.action === "create" ? r.from === null && r.base === null : r.base !== null && (r.action === "move") === (r.from !== null);
  if (!shaped) return "the request is malformed";
  for (const path of pathsOf(r)) {
    try {
      await checkWritePath(deps.vault, parseRelPath(path), { vault: true, roles: key.roles, allowHandoversRead: false });
    } catch (e) {
      if (!(e instanceof Denied)) throw e;
      return `the path is not allowed (${e.kind})`;
    }
    if (await ignored(deps.vault, path)) return "the vault ignores this path";
  }
  if (Buffer.byteLength(r.result) > READ_CAP_BYTES) return TOO_LARGE;
  const stamp = readStamp(r.result);
  if (!stamp || stamp.keyId !== r.keyId || stamp.principal !== key.principal || stamp.provider !== key.egressProvider || (stamp.agent ?? null) !== r.agent) {
    return "the origin stamp does not match the key";
  }
  if (r.v === 1 && r.action === "change" && r.base !== null && sectionsReadDifferentlyBefore(r.base)) {
    return "made by an older version of the service: read the note and write it again";
  }
  return null;
}

async function onMain(vault: string): Promise<boolean> {
  return (await git(["-C", vault, "symbolic-ref", "-q", "HEAD"])).out.trim() === "refs/heads/main";
}

async function edited(vault: string, paths: readonly string[]): Promise<Set<string>> {
  if (paths.length === 0) return new Set();
  const result = await git(["--no-optional-locks", "--literal-pathspecs", "-C", vault, "status", "--porcelain", "-z", "--untracked-files=all", "--", ...paths]);
  if (result.code !== 0) throw new LandFault("git status failed");
  const fields = result.out.split("\0").filter(Boolean);
  const found = new Set<string>();
  for (let i = 0; i < fields.length; i++) {
    const field = fields[i] as string;
    found.add(field.slice(3));
    if (/^[RC]|^.[RC]/.test(field)) found.add(fields[++i] as string);
  }
  return found;
}

async function setAside(deps: LandDeps, record: LandRecord): Promise<Map<string, string>> {
  const live = record.live();
  const aside = new Map<string, string>();
  if (!(await onMain(deps.vault))) {
    for (const r of live) aside.set(r.id, "the vault is not on main");
    return aside;
  }
  const dirty = await edited(deps.vault, [...new Set(live.flatMap(pathsOf))]);
  for (const r of live) {
    if (pathsOf(r).some((p) => dirty.has(p))) {
      aside.set(r.id, "someone is editing this note in the vault");
    } else if (r.action !== "change" && (await findCaseVariant(deps.vault, r.path.split("/"))) !== null) {
      record.setState(r.id, "conflict", "a name that differs only in case exists");
    }
  }
  return aside;
}

const judgeOf = (deps: LandDeps, record: LandRecord) => createJudge(record.history(), deps.scan, { clippingsOpen: deps.clippingsOpen === true });

async function buildAlone(deps: LandDeps, record: LandRecord, repo: LandRepo, ids: readonly string[], base?: string): Promise<Landing | null> {
  const requests = record.live().filter((r) => ids.includes(r.id));
  if (requests.length !== ids.length) return null;
  const items: Item[] = requests.map((request) => ({ request, mode: "approved", reason: null }));
  return buildLanding(repo, items, record.states(), judgeOf(deps, record), base);
}

async function queueOf(deps: LandDeps, record: LandRecord, repo: LandRepo, aside: ReadonlyMap<string, string>, base: string): Promise<Item[]> {
  const approved = new Map<string, readonly string[]>();
  const waiting = new Map(aside);
  for (const yes of record.yeses()) {
    const blockedId = yes.requestIds.find((id) => aside.has(id));
    if (blockedId !== undefined) {
      for (const id of yes.requestIds) waiting.set(id, aside.get(blockedId) as string);
      continue;
    }
    const alone = await buildAlone(deps, record, repo, yes.requestIds, base);
    if (alone === null || yesHash(yes.requestIds, alone.blobs) !== yes.hash) record.dropYes(yes.groupId);
    else for (const id of yes.requestIds) approved.set(id, yes.requestIds);
  }
  let taken = 0;
  const fits = new Map<string, boolean>();
  const take = (id: string): boolean => {
    const group = approved.get(id) ?? [id];
    if (!fits.has(id)) {
      const whole = taken === 0 || taken + group.length <= MAX_WRITES_PER_RUN;
      if (whole) taken += group.length;
      for (const member of group) fits.set(member, whole);
    }
    return fits.get(id) as boolean;
  };
  return record.live().map((request) => {
    const held = record.row(request.id)?.state === "held";
    let reason = waiting.get(request.id) ?? null;
    if (reason === null && (approved.has(request.id) || !held) && !take(request.id)) reason = "waits for the next run";
    const mode = reason !== null ? "wait" : approved.has(request.id) ? "approved" : held ? "held" : "go";
    return { request, mode, reason };
  });
}

function unkept(yes: Yes, landing: Landing): "changed" | "unfit" | null {
  const ids = new Set(yes.requestIds);
  const paths = Object.keys(yes.blobs);
  const mine = landing.placed.filter((w) => ids.has(w.requestId)).length;
  if (mine === ids.size && paths.every((p) => landing.blobs[p] === yes.blobs[p])) return null;
  const overtaken = landing.placed.some((w) => !ids.has(w.requestId) && paths.some((p) => p === w.path || p === w.from));
  if (mine === ids.size || overtaken) return "changed";
  return mine === 0 ? null : "unfit";
}

function settle(record: LandRecord, landing: Landing): string[] {
  const held = new Map<string, number>();
  for (const r of record.live()) if (record.row(r.id)?.state === "held") held.set(r.keyId, (held.get(r.keyId) ?? 0) + 1);
  const ended: string[] = [];
  const inOrder = [...landing.ended].sort(([a], [b]) => (record.row(a)?.seq ?? 0) - (record.row(b)?.seq ?? 0));
  for (const [id, verdict] of inOrder) {
    const row = record.row(id);
    if (!row) continue;
    let { state, reason } = verdict;
    if (state === "held" && row.state !== "held") {
      const count = held.get(row.keyId) ?? 0;
      if (count >= MAX_HELD_PER_KEY) {
        state = "refused";
        reason = "too many held writes for this key";
      } else held.set(row.keyId, count + 1);
    }
    record.setState(id, state, reason);
    ended.push(id);
  }
  for (const [id, reason] of landing.waits) record.setState(id, record.row(id)?.state ?? "waiting", reason);
  return ended;
}

function endedOf(record: LandRecord, settled: readonly string[]): RunReport["ended"] {
  return [...new Set([...record.closed(), ...settled])]
    .map((id) => record.row(id) as StateRow)
    .filter((row) => row.state !== "landed")
    .sort((a, b) => a.seq - b.seq)
    .map(({ id, state, reason }) => ({ id, state, reason: reason as string }));
}

async function reportHalfWay(deps: LandDeps): Promise<void> {
  const mark = join(deps.dir, "half-way");
  const commit = await readFile(mark, "utf8").catch((e: NodeJS.ErrnoException) => {
    if (e.code === "ENOENT") return null;
    throw e;
  });
  if (commit === null) return;
  const landed = (await git(["-C", deps.vault, "merge-base", "--is-ancestor", commit, "refs/heads/main"])).code === 0;
  if (!landed) {
    const text = `luna-land ${new Date(deps.now()).toISOString()}: landing ${commit} stopped half way and may have left changed files in the vault. Look at git status there and put the half-landed notes back`;
    await deps.alert(text).catch(() => {
      throw new LandFault("a landing stopped half way and the alert failed");
    });
  }
  await rm(mark);
}

async function mergeIntoVault(deps: LandDeps, repo: LandRepo, commit: string): Promise<boolean> {
  const mark = join(deps.dir, "half-way");
  await replaceFile(mark, commit);
  const code = await new Promise<number>((done) => {
    execFile(script("land-merge.sh"), [deps.vault, repo.path, commit], { env: { ...process.env, NODE: process.execPath }, timeout: MERGE_TIMEOUT_MS }, (error) =>
      done(error === null ? 0 : typeof error.code === "number" ? error.code : 1),
    );
  });
  if (VAULT_IS_WHOLE.has(code)) await rm(mark);
  else await reportHalfWay(deps);
  if (code !== 0 && code !== NOT_NOW && code !== HALF_WAY) throw new LandFault(`land-merge.sh failed with ${code}`);
  return code === 0;
}

async function sendAlerts(deps: LandDeps, record: LandRecord): Promise<void> {
  const time = new Date(deps.now()).toISOString();
  const send = async (text: string, mark: () => void): Promise<void> => {
    if (!(await deps.alert(`luna-land ${time}: ${text}`).then(() => true, () => false))) return;
    mark();
    await record.save();
  };
  const due = record.groups().filter((g) => record.alertDue("group", g.id));
  if (due.length > 0) {
    const text = due.map((g) => `group ${g.id} with ${g.requestIds.length} write(s): ${g.reasons.join("; ")}`).join(". ");
    await send(`writes wait for a yes. ${text}`, () => due.forEach((g) => record.markAlerted("group", g.id)));
  }
  const approved = new Set(record.yeses().flatMap((yes) => yes.requestIds));
  const late = record.live().filter((r) => (record.row(r.id)?.state === "waiting" || approved.has(r.id)) && deps.now() - Date.parse(r.at) > WAIT_ALERT_MS && record.alertDue("waiting", r.id));
  if (late.length > 0) {
    const text = late.map((r) => `write ${r.id} has waited for more than 30 minutes: ${reasonOf(record, r.id) ?? "not landed yet"}`).join(". ");
    await send(text, () => late.forEach((r) => record.markAlerted("waiting", r.id)));
  }
}

async function removeEnded(outboxDir: string, ids: readonly string[]): Promise<void> {
  const ended = new Set(ids);
  const names = await readdir(outboxDir).catch((e: NodeJS.ErrnoException) => {
    if (e.code === "ENOENT") return [];
    throw e;
  });
  for (const name of names) if (REQUEST_FILE.test(name) && ended.has(name.slice(21, -5))) await rm(join(outboxDir, name), { recursive: true, force: true });
}

async function persist(record: LandRecord, outboxDir: string): Promise<void> {
  const ids = record.ended();
  await record.save();
  await removeEnded(outboxDir, ids);
}

async function recordFinished(record: LandRecord, repo: LandRepo): Promise<void> {
  if (record.pending().length > 0) record.recordLanded(await landedIds(repo));
}

async function pass(deps: LandDeps, repoDir: string, dryRun: boolean): Promise<RunReport> {
  const step = async (n: number): Promise<void> => deps.afterStep?.(n);
  if (!dryRun) await reportHalfWay(deps);
  const record = await openRecord(deps.dir, deps.now);
  const repo = await openLandRepo(repoDir, deps.vault);
  await recordFinished(record, repo);
  await record.takeIn(deps.outboxDir);
  await step(1);
  const { keys } = await readKeysFile(deps.keysFile);
  for (const r of record.live()) {
    const reason = await refusal(deps, keys, r);
    if (reason !== null) record.setState(r.id, "refused", reason);
  }
  await step(2);
  const aside = await setAside(deps, record);
  await step(3);
  const base = await repo.main();
  let queue = await queueOf(deps, record, repo, aside, base);
  await step(4);
  let landing: Landing;
  for (;;) {
    landing = await buildLanding(repo, queue, record.states(), judgeOf(deps, record), base);
    await step(5);
    await step(6);
    const placed = new Set(landing.placed.map((w) => w.requestId));
    const failed = new Set(await checkLanding(repo, landing, queue.map((i) => i.request).filter((r) => placed.has(r.id))));
    if (failed.size > 0) {
      for (const id of failed) record.setState(id, "refused", "the landing would hold something it may not");
      queue = queue.filter((i) => !failed.has(i.request.id));
      continue;
    }
    let again = false;
    for (const yes of record.yeses()) {
      const ids = new Set(yes.requestIds);
      if (!queue.some((i) => i.mode === "approved" && ids.has(i.request.id))) continue;
      const why = unkept(yes, landing);
      if (why === null) continue;
      again = true;
      if (why === "changed") record.dropYes(yes.groupId);
      const out: Pick<Item, "mode" | "reason"> = why === "changed" ? { mode: "held", reason: null } : { mode: "wait", reason: "waits with its group" };
      queue = queue.map((i) => (ids.has(i.request.id) ? { ...i, ...out } : i));
    }
    if (!again) break;
  }
  await step(7);
  const settled = settle(record, landing);
  const placed = landing.placed.map((w) => w.requestId);
  const report: RunReport = { commit: landing.commit, landed: placed, ended: endedOf(record, settled), waiting: [...landing.waits].map(([id, reason]) => ({ id, reason })) };
  if (dryRun) return report;
  if (landing.commit !== null) {
    record.setPlaced(landing.placed);
    await record.save();
    const current = (await readKeysFile(deps.keysFile)).keys;
    const lost = new Set<string>();
    for (const r of record.live().filter((q) => placed.includes(q.id))) {
      const reason = keyRefusal(current, r.keyId, deps.now());
      if (reason === null) continue;
      record.setState(r.id, "refused", reason);
      lost.add(r.id);
    }
    if (lost.size > 0 || !(await mergeIntoVault(deps, repo, landing.commit))) {
      const reason = lost.size > 0 ? "waits for the next run" : "the vault is busy or has changed: trying again";
      const others = placed.filter((id) => !lost.has(id));
      for (const id of others) record.setState(id, record.row(id)?.state ?? "waiting", reason);
      report.landed = [];
      report.ended = endedOf(record, settled);
      report.waiting.push(...others.map((id) => ({ id, reason })));
    }
    await step(8);
    await recordFinished(record, repo);
  }
  await record.save();
  await sendAlerts(deps, record);
  const done = record.ended();
  await record.save();
  await step(9);
  await removeEnded(deps.outboxDir, done);
  await rm(join(deps.dir, "failed"), { force: true });
  return report;
}

export async function runOnce(deps: LandDeps, options: { dryRun?: boolean } = {}): Promise<RunReport> {
  if (!options.dryRun) return withLandLock(deps.dir, () => pass(deps, deps.dir, false));
  const scratch = await mkdtemp(join(tmpdir(), "luna-land-"));
  try {
    return await pass(deps, scratch, true);
  } finally {
    await rm(scratch, { recursive: true, force: true });
  }
}

const escaped = (text: string): string => text.replace(HIDDEN, (c) => `\\u{${(c.codePointAt(0) as number).toString(16)}}`);

export async function listGroups(deps: LandDeps): Promise<string> {
  const record = await openRecord(deps.dir, deps.now);
  const held = record.groups().map((g) => `${g.id}  ${g.requestIds.length} write(s)  ${g.reasons.join("; ")}`);
  const waiting = record.live().filter((r) => record.row(r.id)?.state === "waiting").length;
  return [...held, `${held.length} group(s) wait for a yes, ${waiting} write(s) wait to be landed`].join("\n");
}

function groupOf(record: LandRecord, id: string) {
  const group = record.groups().find((g) => g.id === id);
  if (!group) throw new LandFault("no such group");
  return group;
}

async function yesFor(deps: LandDeps, record: LandRecord, repo: LandRepo, groupId: string, requestIds: string[]): Promise<{ yes: Yes; landing: Landing }> {
  const landing = await buildAlone(deps, record, repo, requestIds);
  if (landing === null || landing.commit === null || landing.placed.length !== requestIds.length) {
    const why = landing === null ? ["a write of the group has ended"] : [...[...landing.ended.values()].map((v) => v.reason), ...landing.waits.values()];
    throw new LandFault(`cannot be approved: ${[...new Set(why)].join("; ")}`);
  }
  const blobs: Blobs = landing.blobs;
  return { yes: { groupId, requestIds, blobs, hash: yesHash(requestIds, blobs) }, landing };
}

export async function showGroup(deps: LandDeps, id: string): Promise<string> {
  return withLandLock(deps.dir, async () => {
    const record = await openRecord(deps.dir, deps.now);
    const repo = await openLandRepo(deps.dir, deps.vault);
    const group = groupOf(record, id);
    const { yes, landing } = await yesFor(deps, record, repo, group.id, group.requestIds);
    const format = "--format=write %(trailers:key=Luna-Write,valueonly,separator=%x2C)";
    const range = `${landing.base}..${landing.commit as string}`;
    const log = await git(["-c", "core.quotePath=false", "-C", repo.path, "log", "--reverse", "--topo-order", "--no-merges", "--patch", format, "--no-color", "--no-ext-diff", "--no-textconv", "--no-renames", "--text", range]);
    if (log.code !== 0) throw new LandFault("git log failed");
    record.setShown(yes);
    await record.save();
    return [SHOW_FIRST_LINE, `group ${group.id}: ${group.requestIds.length} write(s): ${group.reasons.join("; ")}`, escaped(log.out), `to land exactly this: luna-land approve ${group.id} ${yes.hash}`].join("\n");
  });
}

export async function approveGroup(deps: LandDeps, id: string, hash: string): Promise<void> {
  await withLandLock(deps.dir, async () => {
    const record = await openRecord(deps.dir, deps.now);
    const repo = await openLandRepo(deps.dir, deps.vault);
    const shown = record.shown(id);
    if (!shown || shown.hash !== hash) throw new LandFault("this hash was not shown: run show again");
    const { yes } = await yesFor(deps, record, repo, id, shown.requestIds);
    if (yes.hash !== hash) throw new LandFault("the writes no longer give the shown text: run show again");
    record.approve(yes);
    await record.save();
  });
}

export async function rejectGroup(deps: LandDeps, id: string): Promise<void> {
  await withLandLock(deps.dir, async () => {
    const record = await openRecord(deps.dir, deps.now);
    const group = groupOf(record, id);
    for (const requestId of group.requestIds) record.setState(requestId, "rejected", "rejected");
    record.dropYes(group.id);
    await persist(record, deps.outboxDir);
  });
}
