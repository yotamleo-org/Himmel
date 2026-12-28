#!/usr/bin/env bash
# evidence: after the change a clipped X reply keeps its parent under ## In reply to (2 requests), a parent that is already a clip is a wikilink, a cycle keeps the cyclic post once, and a 30-deep chain stops at 3 parents with follow_truncated and at most 6 requests.
# verify: feature
# mutate: marketplace/plugins/obsidian-triage/tools/fxtwitter-enrich.mjs::if (parentList.length) sections.push(renderInReplyTo(parentList))
# not-shown: live requests or vault writes. The offline exercise uses synthetic status and thread responses (https://github.com/FixTweet/FxTwitter).
set -u

repo="${EVIDENCE_REPO:-$PWD}"
w="$(mktemp -d "${TMPDIR:?}/ev-xfollow.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
tool="$repo/marketplace/plugins/obsidian-triage/tools/fxtwitter-enrich.mjs"
[ -f "$tool" ] || { echo "EVIDENCE-CLAIM fails: no enricher at this ref"; exit 1; }

cat > "$w/run.mjs" <<'EOF'
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const root = process.argv[2];
const tool = process.argv[3];
const status = join(root, "status");
const thread = join(root, "thread");
mkdirSync(status, { recursive: true });
mkdirSync(thread, { recursive: true });
process.env.FXT_FIXTURE_DIR = status;
process.env.FXT_THREAD_FIXTURE_DIR = thread;

let mod;
try {
  mod = await import(tool);
} catch (e) {
  console.log(`could not load the enricher: ${e.message}`);
  process.exit(1);
}
if (typeof mod.followChain !== "function" || typeof mod.newFollowState !== "function") {
  console.log("this ref has no follow chain: a reply clip keeps only its own text");
  process.exit(1);
}

const post = (id, handle, text, extra = {}) => ({ id: String(id), text, author: { screen_name: handle }, replies: 0, likes: 0, ...extra });
const putStatus = (t) => writeFileSync(join(status, `${t.id}.json`), JSON.stringify({ code: 200, tweet: t }));
const putThread = (id, posts) => writeFileSync(join(thread, `${id}.json`), JSON.stringify({ code: 200, thread: posts }));
const vault = join(root, "vault");
mkdirSync(join(vault, "Clippings"), { recursive: true });
writeFileSync(join(vault, "Clippings", "Alice - an earlier question.md"), '---\nsource: "https://x.com/alice/status/900"\n---\n\nbody\n');

async function follow(tweet) {
  const canon = `https://x.com/${tweet.author.screen_name}/status/${tweet.id}`;
  const st = mod.newFollowState(vault, tweet.id, { used: 1, skipRateLimit: true });
  const f = await mod.followChain(tweet, canon, st, {});
  return { text: f.sections.join("\n\n"), requests: f.requests, truncated: f.truncated };
}
const show = (title, r) => {
  console.log(`-- ${title} (requests=${r.requests}, truncated=${r.truncated})`);
  for (const l of r.text.split("\n")) if (/^## |^\*\*@|^> |Already clipped/.test(l)) console.log(`   ${l.slice(0, 90)}`);
};

const bad = [];

const reply = post(200, "me", "my answer", { replying_to: "alice", replying_to_status: "199" });
putStatus(reply);
putThread(200, [post(199, "alice", "the question"), reply]);
const a = await follow(reply);
show("a reply whose parent is in the thread answer", a);
if (!/## In reply to/.test(a.text) || !/> the question/.test(a.text)) bad.push("no parent under In reply to");
if (a.requests !== 2) bad.push(`reply cost ${a.requests} requests, not 2`);

const known = post(210, "me", "answer to a clipped post", { replying_to: "alice", replying_to_status: "900" });
putStatus(known);
putThread(210, [post(900, "alice", "COPY-OF-CLIPPED-POST"), known]);
const b = await follow(known);
show("a reply whose parent is already a clip", b);
if (!/Already clipped: \[\[Clippings\/Alice - an earlier question\]\]/.test(b.text)) bad.push("no wikilink for a parent that is a clip");
if (/COPY-OF-CLIPPED-POST/.test(b.text)) bad.push("a clipped parent was copied");

const loop = post(600, "me", "a", { replying_to: "dan", replying_to_status: "601" });
putStatus(loop);
putStatus(post(601, "dan", "b", { replying_to: "me", replying_to_status: "600" }));
const c = await follow(loop);
show("cycle 600 -> 601 -> 600", c);
if ((c.text.match(/^> b$/gm) || []).length !== 1) bad.push("the cyclic post was not kept exactly once");

const deep = post(500, "me", "deep reply", { replying_to: "u", replying_to_status: "499" });
putStatus(deep);
for (let i = 499; i >= 470; i--) putStatus(post(i, "u", `ancestor ${i}`, { replying_to: "u", replying_to_status: String(i - 1) }));
const d = await follow(deep);
show("cap, 30-deep chain", d);
if ((d.text.match(/^> ancestor /gm) || []).length !== 3) bad.push("the chain was not cut at 3 parents");
if (!d.truncated) bad.push("the cut was not recorded as truncated");
if (d.requests > 6) bad.push(`${d.requests} requests, more than 6`);

if (bad.length) {
  console.log(`checks failed: ${bad.join("; ")}`);
  process.exit(1);
}
EOF

echo "reply clips, run through the enricher's follow step on fixtures"
if node "$w/run.mjs" "$w/fx" "$tool"; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: the follow step did not produce the parents, links and caps"
exit 1
