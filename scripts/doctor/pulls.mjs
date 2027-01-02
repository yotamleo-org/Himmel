import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { runLater } from "./git.mjs";

const FIELDS = "number state headRefOid baseRefName headRefName";
const PAGES_OF_NEWS = 10;
const here = path.dirname(fileURLToPath(import.meta.url));

function program() {
  if (process.env.GH_CMD) return process.env.GH_CMD;
  const door = path.join(here, "..", "lib", "gh-read.sh");
  try {
    fs.accessSync(door, fs.constants.X_OK);
    return door;
  } catch {
    return "gh";
  }
}

const positive = (text, otherwise) => (/^\d+$/.test(text ?? "") && Number(text) > 0 ? Number(text) : otherwise);

async function ask(query, values) {
  const args = ["api", "graphql", "-F", "owner=:owner", "-F", "name=:repo"];
  for (const [name, value] of values) args.push("-f", `${name}=${value}`);
  const answer = await runLater(program(), [...args, "-f", `query=${query}`], positive(process.env.UNLANDED_FORGE_TIMEOUT, 30) * 1000);
  if (!answer.ok) return null;
  try {
    const data = JSON.parse(answer.out);
    return !data.errors && data.data?.repository && typeof data.data.repository === "object" ? data.data.repository : null;
  } catch {
    return null;
  }
}

const plain = ({ headRefName, number, state, headRefOid, baseRefName }) => ({ headRefName, number, state, headRefOid, baseRefName });

async function askBatch(pairs) {
  let heads = "";
  let parts = "";
  const values = [];
  pairs.forEach(({ name, tip }, i) => {
    heads += `,$n${i}:String!,$o${i}:GitObjectID!`;
    parts += ` b${i}:pullRequests(headRefName:$n${i},first:100,states:[OPEN,CLOSED,MERGED]){pageInfo{hasNextPage} nodes{${FIELDS}}} t${i}:object(oid:$o${i}){...on Commit{associatedPullRequests(first:10){pageInfo{hasNextPage} nodes{${FIELDS}}}}}`;
    values.push([`n${i}`, name], [`o${i}`, tip]);
  });
  const answer = await ask(`query($owner:String!,$name:String!${heads}){repository(owner:$owner,name:$name){${parts}}}`, values);
  if (!answer) return null;
  const found = [];
  for (const [key, value] of Object.entries(answer)) {
    const list = key.startsWith("b") ? value : value?.associatedPullRequests;
    if (key.startsWith("b") && !Array.isArray(list?.nodes)) return null;
    if (list?.pageInfo?.hasNextPage) return null;
    found.push(...(list?.nodes ?? []).map(plain));
  }
  return pairs.every((_, i) => `b${i}` in answer) ? found : null;
}

async function askNews(since) {
  const found = [];
  let after = "";
  for (let page = 0; page < PAGES_OF_NEWS; page++) {
    const answer = await ask(
      `query($owner:String!,$name:String!,$after:String){repository(owner:$owner,name:$name){pullRequests(first:100,after:$after,orderBy:{field:UPDATED_AT,direction:DESC}){pageInfo{hasNextPage endCursor} nodes{updatedAt ${FIELDS}}}}}`,
      after ? [["after", after]] : [],
    );
    const nodes = answer?.pullRequests?.nodes;
    if (!Array.isArray(nodes)) return { failed: true };
    const fresh = nodes.filter((pull) => Date.parse(pull.updatedAt) / 1000 >= since);
    found.push(...fresh.map(plain));
    if (!answer.pullRequests.pageInfo?.hasNextPage || fresh.length < nodes.length) return { found };
    after = answer.pullRequests.pageInfo.endCursor;
  }
  return { tooMany: true };
}

const pairKey = ({ name, tip }) => `${name}\t${tip}`;

export async function pullRequests(pairs, memory, now, overBudget) {
  let known = [];
  let news = [];
  let asked = new Set();
  if (memory.pulls) {
    const answer = await askNews(memory.pulls.since);
    if (answer.failed) return { failed: true };
    if (!answer.tooMany) {
      news = answer.found;
      known = memory.pulls.list;
      const current = new Set(pairs.map(pairKey));
      asked = new Set(memory.pulls.asked.filter((key) => current.has(key)));
    }
  }
  const open = pairs.filter((pair) => !asked.has(pairKey(pair)));
  const size = positive(process.env.FORGE_BATCH, 100);
  const batches = [];
  for (let i = 0; i < open.length; i += size) batches.push(open.slice(i, i + size));
  const fresh = [];
  let failed = false;
  let partial = false;
  while (batches.length) {
    if (memory.keeps && overBudget()) {
      partial = true;
      break;
    }
    const some = batches.splice(0, 4);
    const answers = await Promise.all(some.map(askBatch));
    failed = answers.includes(null);
    if (failed) break;
    answers.forEach((answer, i) => {
      fresh.push(...answer);
      for (const pair of some[i]) asked.add(pairKey(pair));
    });
  }
  const byNumber = new Map();
  for (const pull of [...known, ...fresh, ...news]) byNumber.set(pull.number, pull);
  const list = [...byNumber.values()].sort((a, b) => a.number - b.number);
  memory.pulls = { since: now - 600, asked: [...asked], list };
  return { failed, partial, list };
}
