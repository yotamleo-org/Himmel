import { createHash } from "node:crypto";
import { git, gitLines, inParts, lines } from "./git.mjs";

const QUOTE = ["-c", "core.quotePath=false"];
const KEY = /\[([A-Z]+-\d+)\]/g;
const OBJECT = /^[0-9a-f]{40,64}$/;

export function readObjects(ids) {
  const found = new Map();
  if (!ids.length) return found;
  const asked = ids.flatMap((id) => [id, `${id}^{tree}`]);
  const answers = git(["cat-file", "--batch-check=%(objectname) %(objecttype)"], { input: `${asked.join("\n")}\n` }).out.split("\n");
  ids.forEach((id, i) => {
    const commit = answers[2 * i] ?? "";
    const tree = answers[2 * i + 1] ?? "";
    found.set(id, { commit: commit.endsWith(" commit"), tree: tree.endsWith(" tree") ? tree.split(" ")[0] : "" });
  });
  return found;
}

function stillMissing(known) {
  const objects = readObjects([...new Set(Object.values(known))].filter(Boolean));
  return Object.entries(known).filter(([, gone]) => gone && !objects.get(gone).commit);
}

export function readGraph(tips, base, known = {}) {
  const asked = new Set(tips);
  const broken = new Map(stillMissing(known).filter(([tip]) => asked.has(tip)));
  const commits = new Map();
  const todo = [tips.filter((tip) => !broken.has(tip))];
  while (todo.length) {
    const some = todo.pop();
    if (!some.length) continue;
    const answer = git(["rev-list", "--parents", "--timestamp", "--stdin"], { input: `${[...some, `^${base}`].join("\n")}\n` });
    if (!answer.ok && some.length > 1) {
      const half = Math.ceil(some.length / 2);
      todo.push(some.slice(0, half), some.slice(half));
      continue;
    }
    if (!answer.ok) broken.set(some[0], answer.err.match(/Could not read ([0-9a-f]{40,64})/)?.[1] ?? "");
    for (const line of answer.ok ? lines(answer.out) : []) {
      const [time, id, ...parents] = line.split(" ");
      commits.set(id, { time: Number(time), parents });
    }
  }
  return { commits, broken };
}

export function reach(graph, tip) {
  const seen = new Set();
  const edge = new Set();
  const todo = [tip];
  while (todo.length) {
    const id = todo.pop();
    const commit = graph.commits.get(id);
    if (!commit) {
      edge.add(id);
      continue;
    }
    if (seen.has(id)) continue;
    seen.add(id);
    todo.push(...commit.parents);
  }
  return { seen, edge };
}

export function readMain(base, old) {
  const known = old && git(["merge-base", "--is-ancestor", old.base, base]).ok ? old : null;
  const range = known ? `${known.base}..${base}` : base;
  const answer = git([...QUOTE, "log", "--topo-order", "-m", "--no-renames", "--name-only", "--format=%x01%H %h%n%B%x02", range]);
  const fresh = [];
  for (const part of answer.out.split("\x01").slice(1)) {
    const cut = part.lastIndexOf("\x02");
    const text = part.slice(0, cut);
    const [id, short] = text.slice(0, text.indexOf("\n")).split(" ");
    const files = lines(part.slice(cut + 1));
    const last = fresh.at(-1);
    if (last?.id === id) last.files = [...new Set([...last.files, ...files])];
    else fresh.push({ id, short, keys: [...new Set([...text.matchAll(KEY)].map((match) => match[1]))], files });
  }
  return { base, commits: [...fresh, ...(known?.commits ?? [])], fresh: known ? fresh : null };
}

export function changedFiles(from, to) {
  const answer = git([...QUOTE, "diff-tree", "-r", "--no-renames", "--name-only", from, to]);
  return answer.ok ? new Set(lines(answer.out)) : null;
}

export async function readNames(pairs) {
  const names = new Map();
  const asked = [...new Set(pairs.map(({ tip, from }) => `${tip} ${from}\n`))];
  await inParts(asked, async (some) => {
    let now;
    let done = 0;
    const ok = await gitLines([...QUOTE, "diff-tree", "-r", "--always", "--no-renames", "--raw", "--stdin"], some.join(""), (line) => {
      if (OBJECT.test(line)) {
        names.set(line, (now = names.get(line) ?? []));
        done++;
      } else if (line.startsWith(":")) now.push(Buffer.from(line.slice(line.indexOf("\t") + 1), "latin1").toString("utf8"));
    });
    return { ok, done };
  });
  return names;
}

async function readSomePatches(asked, patches) {
  let id;
  let now;
  let sum;
  let name;
  let seen = 0;
  const close = () => {
    if (sum) now.set(name, sum.digest("hex"));
    sum = null;
  };
  const ok = await gitLines([...QUOTE, "diff-tree", "-r", "-p", "--always", "--no-renames", "--full-index", "--stdin"], `${asked.join("\n")}\n`, (line) => {
    if (OBJECT.test(line)) {
      close();
      seen++;
      patches.set((id = line), (now = new Map()));
    } else if (line.startsWith("diff --git ")) {
      close();
      name = line;
      sum = createHash("sha1").update(line);
    } else if (sum && !line.startsWith("index ") && !line.startsWith("@@ ")) sum.update(`\n${line}`);
  });
  close();
  if (!ok) patches.delete(id);
  return { ok, done: Math.max(0, seen - 1) };
}

export async function readPatches(asked) {
  const patches = new Map();
  await inParts(asked, (some) => readSomePatches(some, patches));
  return patches;
}

function mergeSome(list) {
  const input = list.map(({ from, ours, theirs }) => `${from ? `${from} -- ` : ""}${ours} ${theirs}\n`).join("");
  const { ok, out } = git(["merge-tree", "--write-tree", "--stdin", "--no-messages"], { input });
  const answers = out.split("\0");
  const found = [];
  let i = 0;
  while (i + 1 < answers.length && found.length < list.length) {
    found.push({ clean: answers[i] === "1", tree: answers[i + 1] });
    i += 2;
    while (i < answers.length && answers[i] !== "") i++;
    i++;
  }
  return { ok: ok || found.length === list.length, found };
}

export async function mergeAll(list) {
  const merges = [];
  await inParts(list, (some) => {
    const { ok, found } = mergeSome(some);
    merges.push(...found);
    if (!ok) merges.push(null);
    return { ok, done: found.length };
  });
  return merges;
}
