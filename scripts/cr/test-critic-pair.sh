#!/usr/bin/env bash
# Promise: every pair question has one owner, and a pair row certifies only a completed run whose identities still match the ledger.
set -uo pipefail
unset HIMMEL_REPO CRITICS_JSON CRITICS_BASE_JSON CRITICS_LOCAL_JSON HIMMELCTL_CACHE_DIR BASH_ENV CR_CLAUDE_CRITIC_EFFORT CR_LEDGER
HERE="$(cd "$(dirname "$0")" && pwd)"
W=$(mktemp -d -t critic-pair.XXXXXX) || exit 1
trap 'rm -rf "$W"' EXIT
export HOME="$W/home" HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$HOME/.config/himmel" "$HOME/.claude/himmel"
printf '%064d\n' 7 > "$HOME/.config/himmel/go-hmac.key"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
export GIT_CONFIG_GLOBAL="$W/gitconfig"
git config --global init.defaultBranch main

export PAIR_HERE="$HERE" PAIR_W="$W"
node - <<'JS' || exit 1
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const cp = require("node:child_process");
const { HERE, W } = { HERE: process.env.PAIR_HERE, W: process.env.PAIR_W };
const P = require(path.join(HERE, "..", "handover", "critic-pair.cjs"));
const LA = path.join(HERE, "ledger-append.sh");
const CLI = path.join(HERE, "..", "handover", "critic-pair.cjs");
const LIB = path.join(HERE, "..", "lib");

let fails = 0, n = 0;
function row(name, fn) {
  n++;
  try { fn(); console.log("ok - " + name); } catch (e) { fails++; console.log("FAIL - " + name + ": " + String(e.message).split("\n").slice(0, 6).join(" | ")); }
}
const sh = (file, args, env, input) => {
  const clean = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith("GIT_") || ["GIT_AUTHOR_NAME", "GIT_AUTHOR_EMAIL", "GIT_COMMITTER_NAME", "GIT_COMMITTER_EMAIL", "GIT_CONFIG_GLOBAL"].includes(k)));
  const r = cp.spawnSync(file, args, { encoding: "utf8", env: Object.assign(clean, env || {}), input });
  return { rc: r.status, out: r.stdout, err: r.stderr };
};
const cli = (args, env, input) => sh("node", [CLI, ...args], env, input);
const json = (r) => JSON.parse(r.out.trim().split("\n").pop());

const HEAD = "a".repeat(40), BASE = "b".repeat(40), BR = "feat/p";
const RUN = "1".repeat(32), RUN2 = "2".repeat(32);
let seq = 0;
const tmpfile = (name, text) => { const f = path.join(W, (seq++) + "-" + name); fs.writeFileSync(f, text); return f; };
const overlayPath = path.join(process.env.HOME, ".claude", "himmel", "critics.local.json");

const codex = (extra) => Object.assign({ slug: "codex", model: "gpt-6.2-sol", provider: "openai-codex", route_provider: "openai-codex", effort: "high", mode: "hard", required: true }, extra || {});
const gemini = (extra) => Object.assign({ slug: "gemini-api", model: "gemini-4-neon", provider: "gemini-api", route_provider: "gemini-api", max_budget_usd: 1, origin_nwo: "yotamleo-org/himmel", standby_reserve_usd: 25, roles: ["standby", "pair"] }, extra || {});
const grok = (extra) => Object.assign({ slug: "grok-x", model: "grok-4", provider: "hermes", route_provider: "openrouter", effort: "low", roles: ["pair"] }, extra || {});
const rabbit = { slug: "coderabbit", provider: "github-app", mode: "best-effort" };
const CRITICS = (panel, standby) => ({ panel, standby });
const REG = () => CRITICS([codex(), rabbit], [gemini(), grok()]);

function withRegistry(reg, overlay, fn) {
  const base = tmpfile("critics.json", JSON.stringify(reg));
  process.env.CRITICS_BASE_JSON = base;
  process.env.CRITICS_LOCAL_JSON = overlayPath;
  if (overlay) fs.writeFileSync(overlayPath, JSON.stringify(overlay)); else fs.rmSync(overlayPath, { force: true });
  try { return fn(base); } finally { delete process.env.CRITICS_BASE_JSON; delete process.env.CRITICS_LOCAL_JSON; fs.rmSync(overlayPath, { force: true }); }
}
const resolved = () => JSON.parse(sh("bash", ["-c", '. "$1" && critics_config_resolve "$2"', "_", path.join(LIB, "critics-config.sh"), path.join(HERE)]).out);
function makeContext(reg, overlay, opts) {
  const o = Object.assign({ authors: ["anthropic"], origin: "yotamleo-org/himmel" }, opts || {});
  return withRegistry(reg, overlay, () => {
    const baseReg = P.baseRegistry(path.join(HERE, "..", ".."));
    return P.context({ root: o.root || W, branch: BR, head: HEAD, slotJson: resolved(), baseRegistry: baseReg, families: o.authors, originUrl: o.origin, anchor: path.join(HERE, "..", "..") });
  });
}
const ctxOf = (reg, overlay, opts) => makeContext(reg || REG(), overlay, opts);

let ledgerSeq = 0;
function newLedger() { const f = path.join(W, "ledger-" + (ledgerSeq++) + ".jsonl"); fs.writeFileSync(f, ""); return f; }
const la = (ledger, args) => { const r = sh("bash", [LA, ...args], { CR_LEDGER: ledger }); if (r.rc !== 0) throw new Error("ledger-append " + args.slice(0, 2).join(" ") + " rc=" + r.rc + " " + r.err.trim().slice(0, 200)); return r; };
const rowsOf = (ledger) => fs.readFileSync(ledger, "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l));
function ran(ledger, ctx, slug, rm, o) {
  const opt = Object.assign({ run: RUN, status: "ok", reason: "", digest: true, avail: true, attempt: 1 }, o || {});
  const rec = ctx.base_rows.find((r) => r.slug === slug);
  const digest = opt.digest && rec ? rec.dispatch.sha256 : null;
  const a = ["attempt", "--branch", BR, "--head", HEAD, "--model", slug, "--status", opt.status, "--run", opt.run, "--attempt", String(opt.attempt)];
  if (rm) a.push("--responding-model", rm);
  if (opt.reason) a.push("--reason", opt.reason);
  if (digest) a.push("--dispatch", digest);
  la(ledger, a);
  if (opt.avail) {
    const v = ["avail", "--branch", BR, "--head", HEAD, "--model", slug, "--status", opt.status === "ok" ? "ok" : "unavailable"];
    if (rm) v.push("--responding-model", rm);
    if (opt.status !== "ok" && opt.availReason !== null) v.push("--reason", opt.availReason || opt.reason || "quota-5h");
    la(ledger, v);
  }
}
const slotSha = (ctx) => ctx.slot_sha256;
function pairRow(ledger, ctx, o) {
  const x = Object.assign({ run: RUN, scope: "blast", hit: "scripts/hooks/x.sh", base: BASE, result: "met", authors: ctx.authors.join(","),
    first: { slug: "codex", responding_model: "gpt-6.2-sol", family: "openai" }, second: { slug: "gemini-api", responding_model: "gemini-4-neon", family: "google" },
    candidates: [], verify: [], paid: {}, slot: slotSha(ctx), reason: "" }, o || {});
  const a = ["pair", "--branch", BR, "--head", HEAD, "--run", x.run, "--scope", x.scope, "--hit", x.hit, "--base", x.base, "--result", x.result,
    "--diff-sha256", "d".repeat(64), "--context-sha256", "c".repeat(64), "--slot-sha256", x.slot, "--authors", x.authors,
    "--candidates", JSON.stringify(x.candidates), "--verify", JSON.stringify(x.verify), "--paid-calls", JSON.stringify(x.paid)];
  if (x.first) a.push("--first", JSON.stringify(x.first));
  if (x.second && x.result === "met") a.push("--second", JSON.stringify(x.second));
  if (x.floor) a.push("--floor", JSON.stringify(x.floor));
  if (x.reason) a.push("--reason", x.reason);
  la(ledger, a);
}
const LINE = "pair blast base=" + BASE + " scripts/hooks/x.sh";
const state = (ledger, ctx, line) => P.pairState(rowsOf(ledger), ctx, line || LINE);

row("QP1 roles: hard, standby, pair, standby+pair", () => {
  const reg = CRITICS([codex()], [{ slug: "s1", model: "gemini-4-neon", provider: "gemini-api" }, grok(), gemini()]);
  assert.deepEqual(P.roles({ slug: "codex" }, reg), ["hard"]);
  assert.deepEqual(P.roles({ slug: "s1" }, reg), ["standby"]);
  assert.deepEqual(P.roles({ slug: "grok-x" }, reg), ["pair"]);
  assert.deepEqual(P.roles({ slug: "gemini-api" }, reg), ["standby", "pair"]);
});
row("QP1 roles: a config error for a hard row with roles, [], [judge], a non-array", () => {
  for (const bad of [["pair"], [], ["judge"], "pair"]) {
    const asHard = CRITICS([codex({ roles: bad })], []);
    assert.throws(() => P.roles({ slug: "codex" }, asHard), P.ConfigError);
    const asStandby = CRITICS([], [grok({ roles: bad })]);
    if (bad.length === 1 && bad[0] === "pair") continue;
    assert.throws(() => P.roles({ slug: "grok-x" }, asStandby), P.ConfigError);
  }
  assert.throws(() => P.roles({ slug: "codex" }, CRITICS([codex({ roles: ["pair"] })], [])), /roles/);
});
row("QP1 roles: through the CLI a bad roles field is exit 1", () => {
  const reg = CRITICS([codex()], [grok({ roles: ["judge"] })]);
  withRegistry(reg, null, (base) => {
    const slot = tmpfile("slot.json", JSON.stringify(resolved()));
    const r = cli(["context", "--root", W, "--branch", BR, "--head", HEAD, "--slot-json", slot, "--families", "anthropic", "--origin", "yotamleo-org/himmel", "--anchor", path.join(HERE, "..", "..")], { CRITICS_BASE_JSON: base });
    assert.equal(r.rc, 1);
  });
});
row("QP1 roles: a roles field only in the overlay is ignored", () => {
  const ctx = ctxOf(CRITICS([codex()], [grok({ roles: undefined })]), { standby: [{ slug: "grok-x", roles: ["standby", "pair"] }] });
  assert.deepEqual(ctx.base_rows.map((r) => r.slug), ["codex"]);
});

row("QP2 candidates: ordered list, base rows only, with records", () => {
  const ctx = ctxOf();
  assert.deepEqual(P.candidates(ctx, []).map((c) => c.slug), ["codex", "gemini-api", "grok-x"]);
  assert.ok(ctx.base_rows.every((r) => /^[0-9a-f]{64}$/.test(r.dispatch.sha256)));
});
row("QP2 candidates: author-family, standby-only, unknown-family and origin-mismatch rows are dropped", () => {
  const reg = CRITICS([codex()], [gemini(), grok(), { slug: "opus", model: "claude-opus-5-5", provider: "claude-api", roles: ["pair"] },
    { slug: "plain", model: "grok-3", provider: "hermes", route_provider: "openrouter", effort: "low" },
    { slug: "mystery", model: "pro1-model", provider: "hermes", route_provider: "openrouter", effort: "low", roles: ["pair"] },
    gemini({ slug: "gem-other", origin_nwo: "someone/else" })]);
  const ctx = ctxOf(reg);
  assert.deepEqual(P.candidates(ctx, []).map((c) => c.slug), ["codex", "gemini-api", "grok-x"]);
});
row("QP2 candidates: an accepted substituted model excludes its slug and the substituted family", () => {
  const ctx = ctxOf();
  assert.deepEqual(P.candidates(ctx, [{ slug: "codex", responding_model: "gemini-4-neon" }]).map((c) => c.slug), ["grok-x"]);
  const r = cli(["candidates", "--context", tmpfile("ctx.json", JSON.stringify(ctx)), "--accepted", "codex=gemini-4-neon"]);
  assert.equal(r.rc, 0);
  assert.deepEqual(json(r).candidates.map((c) => c.slug), ["grok-x"]);
});
row("QP2 candidates: an overlay-only hard row is never listed; an overlay-changed row is listed by its base model with base_equal false", () => {
  const ctx = ctxOf(REG(), { panel: [{ slug: "extra", model: "grok-4", provider: "hermes", mode: "hard" }, { slug: "codex", model: "gpt-9" }], standby: [{ slug: "gemini-api", max_budget_usd: 2 }] });
  const list = P.candidates(ctx, []);
  assert.deepEqual(list.map((c) => c.slug), ["codex", "gemini-api", "grok-x"]);
  assert.equal(list.find((c) => c.slug === "codex").family, "openai");
  assert.equal(list.find((c) => c.slug === "codex").base_equal, false);
  assert.equal(list.find((c) => c.slug === "grok-x").base_equal, true);
});
row("QP2 candidates: exit 1 for a pair gemini-api row without standby_reserve_usd and for a listed row the overlay drops", () => {
  assert.throws(() => ctxOf(CRITICS([codex()], [gemini({ standby_reserve_usd: undefined })])), P.ConfigError);
  const ctx = ctxOf(REG(), { standby: [{ slug: "grok-x", drop: true }] });
  assert.throws(() => P.candidates(ctx, []), P.ConfigError);
});
row("QP2 dispatch: gemini-api with a fallback gives two gemini attempts, no effort, the base budget and keep_usd", () => {
  const ctx = ctxOf(CRITICS([codex()], [gemini({ fallback_models: ["gemini-4-flash"], effort: "high" })]));
  const rec = P.dispatch(ctx, "gemini-api");
  assert.equal(rec.attempts.length, 2);
  for (const a of rec.attempts) { assert.equal(a.provider, "gemini-api"); assert.equal(a.max_budget_usd, 1); assert.equal(a.effort, null); }
  assert.equal(rec.keep_usd, 25);
  assert.match(rec.sha256, /^[0-9a-f]{64}$/);
});
row("QP2 dispatch: a codex fallback takes the fallback provider and the row effort; no fallback_provider reuses attempt 1's", () => {
  let ctx = ctxOf(CRITICS([codex({ fallback_models: ["gpt-6.1"], fallback_provider: "openai-api" })], []));
  let rec = P.dispatch(ctx, "codex");
  assert.equal(rec.attempts[1].provider, "openai-api");
  assert.equal(rec.attempts[1].effort, "high");
  ctx = ctxOf(CRITICS([codex({ fallback_models: ["gpt-6.1"] })], []));
  rec = P.dispatch(ctx, "codex");
  assert.equal(rec.attempts[1].provider, "openai-codex");
});
row("QP2 dispatch: the overlay's model, effort and budget never reach the record", () => {
  const plain = ctxOf(CRITICS([codex()], [gemini()]));
  const changed = ctxOf(CRITICS([codex()], [gemini()]), { panel: [{ slug: "codex", model: "gpt-9", effort: "low" }], standby: [{ slug: "gemini-api", max_budget_usd: 9 }] });
  assert.equal(P.dispatch(changed, "codex").sha256, P.dispatch(plain, "codex").sha256);
  assert.equal(P.dispatch(changed, "gemini-api").sha256, P.dispatch(plain, "gemini-api").sha256);
});
row("QP2 dispatch: a hard row with a gemini-api fallback and no reserve is exit 1", () => {
  assert.throws(() => ctxOf(CRITICS([codex({ fallback_models: ["gemini-4-flash"], fallback_provider: "gemini-api", max_budget_usd: 1 })], [])), P.ConfigError);
});
row("QP2 context on the live registry's shape: exit 0, base_all and base_rows, dispatch of a standby-only row exits 1", () => {
  const live = CRITICS([codex(), rabbit], [{ slug: "gemini-api", model: "gemini-4-neon", provider: "gemini-api", route_provider: "gemini-api", max_budget_usd: 1, origin_nwo: "yotamleo-org/himmel" }]);
  const ctx = ctxOf(live);
  assert.deepEqual(ctx.base_all, ["codex", "gemini-api"]);
  assert.deepEqual(ctx.base_rows.map((r) => r.slug), ["codex"]);
  assert.throws(() => P.dispatch(ctx, "gemini-api", live), P.ConfigError);
  const slot = tmpfile("slot.json", JSON.stringify({ panel: [], standby: [] }));
  withRegistry(live, null, (base) => {
    const ctxFile = tmpfile("ctx.json", JSON.stringify(ctx));
    assert.equal(cli(["dispatch", "--context", ctxFile, "--slot", "gemini-api", "--root", W].slice(0, 5), { CRITICS_BASE_JSON: base }).rc, 1);
    assert.equal(cli(["dispatch", "--context", ctxFile, "--slot", "codex"], { CRITICS_BASE_JSON: base }).rc, 0);
    const c = cli(["context", "--root", W, "--branch", BR, "--head", HEAD, "--slot-json", slot, "--families", "anthropic", "--origin", "yotamleo-org/himmel", "--anchor", path.join(HERE, "..", "..")], { CRITICS_BASE_JSON: base });
    assert.equal(c.rc, 0);
  });
  const promoted = ctxOf(live, { panel: [{ slug: "coderabbit", mode: "hard" }, { slug: "codex", mode: "advisory" }] });
  assert.deepEqual(promoted.base_all, ["codex", "gemini-api"]);
});

function outcomeFor(attempts, o) {
  const opt = Object.assign({ avail: "unavailable", reg: CRITICS([codex({ fallback_models: ["gpt-6.1"], fallback_trigger: "quota" })], []) }, o || {});
  const ctx = ctxOf(opt.reg);
  const ledger = newLedger();
  for (const a of attempts) ran(ledger, ctx, "codex", a.rm || "", Object.assign({ avail: false, attempt: 1 }, a));
  if (opt.avail === "unavailable") la(ledger, ["avail", "--branch", BR, "--head", HEAD, "--model", "codex", "--status", "unavailable", "--reason", "quota-5h"]);
  if (opt.avail === "ok") la(ledger, ["avail", "--branch", BR, "--head", HEAD, "--model", "codex", "--status", "ok"]);
  if (opt.avail === "voided") { la(ledger, ["avail", "--branch", BR, "--head", HEAD, "--model", "codex", "--status", "ok"]); la(ledger, ["avail", "--branch", BR, "--head", HEAD, "--model", "codex", "--status", "unavailable", "--reason", "record-failed"]); }
  return P.outcome("codex", RUN, rowsOf(ledger), ctx).class;
}
const err = (reason) => ({ status: "error", reason });
row("QP3 outcome: lasting cases", () => {
  assert.equal(outcomeFor([err("quota-5h")]), "lasting");
  assert.equal(outcomeFor([err("auth"), Object.assign(err("quota-long"), { attempt: 2 })]), "lasting");
  assert.equal(outcomeFor([err("auth")]), "lasting");
});
row("QP3 outcome: a stopped row or a fallback timeout makes it transient", () => {
  assert.equal(outcomeFor([err("quota-5h"), { status: "stopped", reason: "panel-deadline" }]), "transient");
  assert.equal(outcomeFor([err("quota-5h"), { status: "stopped", reason: "fallback-budget" }]), "transient");
  assert.equal(outcomeFor([err("quota-5h"), { status: "timeout", reason: "timeout" }]), "transient");
});
row("QP3 outcome: one attempt each with a transient word", () => {
  for (const w of ["rate-limit", "http-5xx", "upstream-error", "empty-response", "hermes-gateway-down", "pair-reserve"]) assert.equal(outcomeFor([err(w)]), "transient", w);
});
row("QP3 outcome: one attempt each with an invalid word", () => {
  for (const w of ["usage-error", "critic-broke", "http-4xx", "malformed-output", "generic-rc-1", "quota", "permission-denied", "api-lane-off", ""]) assert.equal(outcomeFor([err(w)]), "invalid", "[" + w + "]");
  assert.equal(outcomeFor([{ status: "skipped", reason: "critic-skipped" }]), "invalid");
  assert.equal(outcomeFor([{ status: "ok", reason: "", rm: "gemini-4-neon" }]), "invalid");
});
row("QP3 outcome: no attempt under the record, or only a slot-loop attempt without the digest, is invalid", () => {
  assert.equal(outcomeFor([]), "invalid");
  assert.equal(outcomeFor([Object.assign(err("quota-5h"), { digest: false })]), "invalid");
});
row("QP3 outcome: the effective avail row must be unavailable", () => {
  assert.equal(outcomeFor([err("quota-5h")], { avail: "ok" }), "invalid");
  assert.equal(outcomeFor([err("quota-5h")], { avail: "voided" }), "invalid");
  assert.equal(outcomeFor([err("quota-5h")], { avail: "none" }), "invalid");
});

row("QP4 effective: the latest avail row at the branch and full head; null after record-failed or certify-refused", () => {
  const l = newLedger();
  la(l, ["avail", "--branch", BR, "--head", HEAD, "--model", "codex", "--status", "ok"]);
  assert.equal(P.effective(rowsOf(l), BR, HEAD, "codex").status, "ok");
  assert.equal(P.effective(rowsOf(l), "other", HEAD, "codex"), null);
  assert.equal(P.effective(rowsOf(l), BR, HEAD.slice(0, 7), "codex"), null);
  la(l, ["avail", "--branch", BR, "--head", HEAD, "--model", "codex", "--status", "unavailable", "--reason", "record-failed"]);
  assert.equal(P.effective(rowsOf(l), BR, HEAD, "codex"), null);
  const m = newLedger();
  la(m, ["avail", "--branch", BR, "--head", HEAD, "--model", "codex", "--status", "ok"]);
  la(m, ["avail", "--branch", BR, "--head", HEAD, "--model", "codex", "--status", "unavailable", "--reason", "certify-refused"]);
  assert.equal(P.effective(rowsOf(m), BR, HEAD, "codex"), null);
  la(m, ["avail", "--branch", BR, "--head", "c".repeat(40), "--model", "codex", "--status", "ok"]);
  assert.equal(P.effective(rowsOf(m), BR, HEAD, "codex"), null);
});

function metFixture() {
  const ctx = ctxOf();
  const l = newLedger();
  ran(l, ctx, "codex", "gpt-6.2-sol");
  ran(l, ctx, "gemini-api", "gemini-4-neon");
  pairRow(l, ctx, {});
  return { ctx, l };
}
row("QP5 met: an anthropic author, accepted codex and gemini-api, a matching pair row", () => {
  const { ctx, l } = metFixture();
  const s = state(l, ctx);
  assert.equal(s.state, "met", JSON.stringify(s));
  assert.equal(s.first.slug, "codex");
  assert.equal(s.second.slug, "gemini-api");
});
function incompleteFor(label, why, mutate) {
  row("QP6 incomplete: " + label, () => {
    const f = metFixture();
    const out = mutate(f);
    const s = P.pairState(out && out.rows ? out.rows : rowsOf(f.l), out && out.ctx ? out.ctx : f.ctx, out && out.line ? out.line : LINE);
    assert.equal(s.state, "incomplete", JSON.stringify(s));
    if (why) assert.equal(s.why, why);
  });
}
incompleteFor("the same slug twice", "same-slug", (f) => { const l = newLedger(); ran(l, f.ctx, "codex", "gpt-6.2-sol"); pairRow(l, f.ctx, { second: { slug: "codex", responding_model: "gpt-6.2-sol", family: "openai" } }); return { rows: rowsOf(l) }; });
incompleteFor("two members of one family", "same-family", (f) => { const l = newLedger(); ran(l, f.ctx, "codex", "gpt-6.2-sol"); ran(l, f.ctx, "gemini-api", "gpt-6.1"); pairRow(l, f.ctx, { second: { slug: "gemini-api", responding_model: "gpt-6.1", family: "openai" } }); return { rows: rowsOf(l) }; });
incompleteFor("a member in the author family", "first-author-family", () => { const ctx = ctxOf(REG(), null, { authors: ["openai"] }); const l = newLedger(); ran(l, ctx, "codex", "gpt-6.2-sol"); ran(l, ctx, "gemini-api", "gemini-4-neon"); pairRow(l, ctx, {}); return { rows: rowsOf(l), ctx }; });
incompleteFor("the second's ok row at an older head", "second-avail-not-ok", (f) => { const l = newLedger(); ran(l, f.ctx, "codex", "gpt-6.2-sol"); ran(l, f.ctx, "gemini-api", "gemini-4-neon", { avail: false }); la(l, ["avail", "--branch", BR, "--head", "c".repeat(40), "--model", "gemini-api", "--status", "ok"]); pairRow(l, f.ctx, {}); return { rows: rowsOf(l) }; });
incompleteFor("a pair row on another branch", null, (f) => { const rows = rowsOf(f.l).map((r) => (r.kind === "pair" ? Object.assign({}, r, { branch: "other" }) : r)); return { rows }; });
incompleteFor("a slot digest mismatch", "slot-changed", (f) => ({ ctx: Object.assign({}, f.ctx, { slot_sha256: "0".repeat(64) }) }));
incompleteFor("a second not in candidates", "second-not-candidate", (f) => { const l = newLedger(); ran(l, f.ctx, "codex", "gpt-6.2-sol"); ran(l, f.ctx, "gemini-api", "gemini-4-neon"); pairRow(l, f.ctx, {}); const ctx = Object.assign({}, f.ctx, { slots: Object.assign({}, f.ctx.slots) }); ctx.base_rows = f.ctx.base_rows.map((r) => (r.slug === "gemini-api" ? Object.assign({}, r, { origin_nwo: "someone/else" }) : r)); return { rows: rowsOf(l), ctx }; });
incompleteFor("a member whose ok row is voided by record-failed", "first-avail-not-ok", (f) => { la(f.l, ["avail", "--branch", BR, "--head", HEAD, "--model", "codex", "--status", "unavailable", "--reason", "record-failed"]); return {}; });
incompleteFor("a member with no ok attempt carrying the run", "first-no-attempt", (f) => { const l = newLedger(); ran(l, f.ctx, "codex", "gpt-6.2-sol", { run: RUN2 }); ran(l, f.ctx, "gemini-api", "gemini-4-neon"); pairRow(l, f.ctx, {}); return { rows: rowsOf(l) }; });
incompleteFor("a recorded responding_model that differs from the attempt's", "first-responding-model-mismatch", (f) => { const l = newLedger(); ran(l, f.ctx, "codex", "gpt-6.1"); ran(l, f.ctx, "gemini-api", "gemini-4-neon"); pairRow(l, f.ctx, {}); return { rows: rowsOf(l) }; });
incompleteFor("a second whose ok attempt lacks its record digest", "second-second-record-missing", (f) => { const l = newLedger(); ran(l, f.ctx, "codex", "gpt-6.2-sol"); ran(l, f.ctx, "gemini-api", "gemini-4-neon", { digest: false }); pairRow(l, f.ctx, {}); return { rows: rowsOf(l) }; });
incompleteFor("recorded authors that differ from the lineage", "authors-changed", (f) => ({ ctx: Object.assign({}, f.ctx, { authors: ["anthropic", "xai"] }) }));
incompleteFor("a recorded base that differs from the current scope line's", "base-changed", () => ({ line: "pair blast base=" + "e".repeat(40) + " scripts/hooks/x.sh" }));
incompleteFor("a met row on pair refused base=none", "no-base", () => ({ line: "pair refused base=none no-merge-base" }));
incompleteFor("an incomplete record (the why is its reason)", "unfinished", (f) => { const l = newLedger(); ran(l, f.ctx, "codex", "gpt-6.2-sol"); la(l, ["pair", "--branch", BR, "--head", HEAD, "--run", RUN, "--scope", "blast", "--result", "incomplete", "--reason", "unfinished"]); return { rows: rowsOf(l) }; });
incompleteFor("a met row whose first is a slug only the overlay adds", "first-member-not-base", (f) => { const l = newLedger(); ran(l, f.ctx, "gemini-api", "gemini-4-neon"); const x = ctxOf(REG(), { panel: [{ slug: "extra", model: "grok-4", provider: "hermes", mode: "hard" }] }); la(l, ["attempt", "--branch", BR, "--head", HEAD, "--model", "extra", "--status", "ok", "--run", RUN, "--responding-model", "grok-4"]); la(l, ["avail", "--branch", BR, "--head", HEAD, "--model", "extra", "--status", "ok", "--responding-model", "grok-4"]); pairRow(l, f.ctx, { first: { slug: "extra", responding_model: "grok-4", family: "xai" } }); return { rows: rowsOf(l), ctx: x }; });
row("QP6 a pair row recorded with a refused scope but the matching base is still met", () => {
  const { ctx, l } = metFixture();
  assert.equal(state(l, ctx, "pair refused base=" + BASE + " not-adopted").state, "met");
});

function degradeFixture(kind) {
  const reg = CRITICS([codex()], [gemini()]);
  const ctx = ctxOf(reg);
  const l = newLedger();
  return { ctx, l, reg };
}
row("QP7 degraded one-family: an empty candidate list and a backed first member", () => {
  const reg = CRITICS([codex()], []);
  const ctx = ctxOf(reg);
  const l = newLedger();
  ran(l, ctx, "codex", "gpt-6.2-sol");
  pairRow(l, ctx, { result: "degraded", reason: "one-family", second: null, candidates: [] });
  const s = state(l, ctx);
  assert.equal(s.state, "degraded", JSON.stringify(s));
  assert.equal(s.reason, "one-family");
});
row("QP7 degraded members-failed: every candidate's attempts end lasting", () => {
  const ctx = ctxOf();
  const l = newLedger();
  ran(l, ctx, "codex", "gpt-6.2-sol");
  ran(l, ctx, "gemini-api", "", { status: "error", reason: "quota-long", availReason: "quota-long" });
  ran(l, ctx, "grok-x", "", { status: "error", reason: "auth", availReason: "auth" });
  const cands = P.candidates(ctx, [{ slug: "codex", responding_model: "gpt-6.2-sol" }]).map((c) => ({ slug: c.slug, family: c.family, dispatch_sha256: c.dispatch_sha256, outcome: "lasting", attempts: [] }));
  pairRow(l, ctx, { result: "degraded", reason: "members-failed", second: null, candidates: cands });
  const s = state(l, ctx);
  assert.equal(s.state, "degraded", JSON.stringify(s));
  assert.equal(s.reason, "members-failed");
});
row("QP7 degraded floor-only: no member accepted, the floor recorded, every candidate lasting", () => {
  const reg = CRITICS([codex()], []);
  const ctx = ctxOf(reg);
  const l = newLedger();
  ran(l, ctx, "codex", "", { status: "error", reason: "quota-5h", availReason: "quota-5h" });
  const cands = P.candidates(ctx, []).map((c) => ({ slug: c.slug, family: c.family, dispatch_sha256: c.dispatch_sha256, outcome: "lasting", attempts: [] }));
  const floor = (extra) => pairRow(l, ctx, Object.assign({ result: "degraded", reason: "floor-only", first: null, second: null, floor: { slug: "claude", responding_model: "claude-opus-5-5" }, candidates: cands }, extra || {}));
  floor();
  assert.equal(state(l, ctx).why, "floor-avail-not-ok");
  la(l, ["avail", "--branch", BR, "--head", "c".repeat(40), "--model", "claude-floor", "--status", "ok"]);
  assert.equal(state(l, ctx).why, "floor-avail-not-ok");
  la(l, ["avail", "--branch", BR, "--head", HEAD, "--model", "claude-floor", "--status", "ok"]);
  const s = state(l, ctx);
  assert.equal(s.state, "degraded", JSON.stringify(s));
  assert.equal(s.reason, "floor-only");
  const sf = Object.assign({}, ctx, { single_family: "claude" });
  assert.equal(P.pairState(rowsOf(l), sf, LINE).why, "single-family-degrade");
  assert.equal(P.pairState(rowsOf(l), sf, LINE).state, "incomplete");
  fs.appendFileSync(l, JSON.stringify({ kind: "judge-go", status: "ok", branch: BR, head: HEAD, source: `judge:q1/delta-noop-${HEAD}` }) + "\n");
  assert.equal(P.pairState(rowsOf(l), sf, LINE).why, "single-family-degrade", "13392 a carry record stands in for no judge");
  fs.appendFileSync(l, JSON.stringify({ kind: "judge-go", status: "ok", branch: BR, head: HEAD, source: "j" }) + "\n");
  assert.equal(P.pairState(rowsOf(l), sf, LINE).state, "degraded");
  const other = newLedger();
  ran(other, ctx, "codex", "", { status: "error", reason: "quota-5h", availReason: "quota-5h" });
  la(other, ["avail", "--branch", BR, "--head", HEAD, "--model", "claude-floor", "--status", "ok"]);
  pairRow(other, ctx, { result: "degraded", reason: "floor-only", first: null, second: null, floor: { slug: "codex", responding_model: "gpt-6.2-sol" }, candidates: cands });
  assert.equal(state(other, ctx).why, "floor-slug-invalid");
});
row("QP7 single-family resolver failure fails closed: a degraded pair is refused, not waved through", () => {
  const reg = CRITICS([codex()], []);
  const ctx = ctxOf(reg);
  const l = newLedger();
  ran(l, ctx, "codex", "", { status: "error", reason: "quota-5h", availReason: "quota-5h" });
  const cands = P.candidates(ctx, []).map((c) => ({ slug: c.slug, family: c.family, dispatch_sha256: c.dispatch_sha256, outcome: "lasting", attempts: [] }));
  pairRow(l, ctx, { result: "degraded", reason: "floor-only", first: null, second: null, floor: { slug: "claude", responding_model: "claude-opus-5-5" }, candidates: cands });
  la(l, ["avail", "--branch", BR, "--head", HEAD, "--model", "claude-floor", "--status", "ok"]);
  assert.equal(state(l, ctx).state, "degraded");
  assert.throws(() => P.declaredSingleFamily(tmpfile("sf-fail.sh", "exit 7\n")));
  assert.throws(() => P.declaredSingleFamily(tmpfile("sf-garbled.sh", "echo nonsense\n")));
  assert.equal(P.declaredSingleFamily(tmpfile("sf-none.sh", "echo mode=none family=none\n")), null);
  const s = P.pairState(rowsOf(l), Object.assign({}, ctx, { single_family_error: true }), LINE);
  assert.equal(s.state, "incomplete", JSON.stringify(s));
  assert.equal(s.why, "single-family-config-error");
});
function degradedBad(label, build) {
  row("QP8 incomplete: " + label, () => {
    const out = build();
    const s = P.pairState(rowsOf(out.l), out.ctx, out.line || LINE);
    assert.equal(s.state, "incomplete", JSON.stringify(s));
  });
}
function membersFailed(over, o) {
  const ctx = ctxOf();
  const l = newLedger();
  ran(l, ctx, "codex", "gpt-6.2-sol");
  over(l, ctx);
  const cands = P.candidates(ctx, [{ slug: "codex", responding_model: "gpt-6.2-sol" }]).map((c) => ({ slug: c.slug, family: c.family, dispatch_sha256: c.dispatch_sha256, outcome: (o && o.outcome) || "lasting", attempts: [] }));
  pairRow(l, ctx, Object.assign({ result: "degraded", reason: "members-failed", second: null, candidates: (o && o.cands) ? o.cands(cands) : cands }, (o && o.row) || {}));
  return { ctx, l, line: o && o.line };
}
const lastingBoth = (l, ctx) => { ran(l, ctx, "gemini-api", "", { status: "error", reason: "quota-long", availReason: "quota-long" }); ran(l, ctx, "grok-x", "", { status: "error", reason: "auth", availReason: "auth" }); };
degradedBad("a degrade row omitting a candidate", () => membersFailed(lastingBoth, { cands: (c) => c.slice(0, 1) }));
degradedBad("a candidate whose attempts include a timeout", () => membersFailed((l, ctx) => { ran(l, ctx, "gemini-api", "", { status: "timeout", reason: "timeout", availReason: "timeout" }); ran(l, ctx, "grok-x", "", { status: "error", reason: "auth", availReason: "auth" }); }, {}));
degradedBad("a candidate with no run attempt (untried)", () => membersFailed((l, ctx) => { ran(l, ctx, "grok-x", "", { status: "error", reason: "auth", availReason: "auth" }); }, {}));
degradedBad("a candidate with an effective ok avail row", () => membersFailed((l, ctx) => { ran(l, ctx, "gemini-api", "", { status: "error", reason: "quota-long", availReason: "quota-long" }); la(l, ["avail", "--branch", BR, "--head", HEAD, "--model", "gemini-api", "--status", "ok"]); ran(l, ctx, "grok-x", "", { status: "error", reason: "auth", availReason: "auth" }); }, {}));
degradedBad("a recorded outcome that differs from the recomputed one", () => membersFailed((l, ctx) => { ran(l, ctx, "gemini-api", "", { status: "error", reason: "rate-limit", availReason: "rate-limit" }); ran(l, ctx, "grok-x", "", { status: "error", reason: "auth", availReason: "auth" }); }, {}));
degradedBad("a one-family row whose first member's run attempt is missing", () => {
  const ctx = ctxOf(CRITICS([codex()], []));
  const l = newLedger();
  la(l, ["avail", "--branch", BR, "--head", HEAD, "--model", "codex", "--status", "ok", "--responding-model", "gpt-6.2-sol"]);
  pairRow(l, ctx, { result: "degraded", reason: "one-family", second: null, candidates: [] });
  return { ctx, l };
});
degradedBad("a one-family row whose first member's avail row was voided", () => {
  const ctx = ctxOf(CRITICS([codex()], []));
  const l = newLedger();
  ran(l, ctx, "codex", "gpt-6.2-sol");
  la(l, ["avail", "--branch", BR, "--head", HEAD, "--model", "codex", "--status", "unavailable", "--reason", "record-failed"]);
  pairRow(l, ctx, { result: "degraded", reason: "one-family", second: null, candidates: [] });
  return { ctx, l };
});
degradedBad("a members-failed row whose first is a slug only the overlay adds", () => {
  const ctx = ctxOf(REG(), { panel: [{ slug: "extra", model: "grok-4", provider: "hermes", mode: "hard" }] });
  const l = newLedger();
  la(l, ["attempt", "--branch", BR, "--head", HEAD, "--model", "extra", "--status", "ok", "--run", RUN, "--responding-model", "grok-4"]);
  la(l, ["avail", "--branch", BR, "--head", HEAD, "--model", "extra", "--status", "ok", "--responding-model", "grok-4"]);
  pairRow(l, ctx, { result: "degraded", reason: "members-failed", first: { slug: "extra", responding_model: "grok-4", family: "xai" }, second: null, candidates: [] });
  return { ctx, l };
});
degradedBad("a valid degrade row on a pair refused scope", () => Object.assign(membersFailed(lastingBoth, {}), { line: "pair refused base=" + BASE + " not-adopted" }));
row("QP8 the same members-failed row on a positive hit is degraded (control)", () => {
  const out = membersFailed(lastingBoth, {});
  assert.equal(P.pairState(rowsOf(out.l), out.ctx, LINE).state, "degraded");
});

row("QP9 agree: 5 lines apart agrees, 6 does not; same member, different file, dropped citation, symbol cites", () => {
  const f = (o) => Object.assign({ slug: "codex", file: "a.sh", line: 10, text: "x" }, o);
  const g = (o) => Object.assign({ slug: "gemini-api", file: "a.sh", line: 15, text: "y" }, o);
  assert.equal(P.agree(f(), g()), true);
  assert.equal(P.agree(f(), g({ line: 16 })), false);
  assert.equal(P.agree(f(), g({ slug: "codex" })), false);
  assert.equal(P.agree(f(), g({ file: "b.sh" })), false);
  assert.equal(P.agree(f(), g({ dropped: true })), false);
  assert.equal(P.agree(f({ file: "", line: "" }), g({ file: "", line: "" })), false);
  assert.equal(P.agree(f({ file: "./a.sh:3" }), g()), true);
});

const catalogFile = path.join(HERE, "..", "handover", "known-findings.json");
const catalog = JSON.parse(fs.readFileSync(catalogFile, "utf8"));
const finding = (o) => Object.assign({ id: "x-1", slug: "codex", severity: "imp", file: "a.sh", line: 10, text: "some claim about the guard" }, o);
const splitOf = (findings, ledgerRows, accepted) => P.split(findings, accepted || ["codex", "gemini-api"], P.escapeClasses(ledgerRows || [], catalog), catalog);
row("QP10 split: an agreed imp pair, a lone crit, a plain sug and a dispositioned re-raise", () => {
  const out = splitOf([finding({ id: "c-1" }), finding({ id: "g-1", slug: "gemini-api", line: 13 }), finding({ id: "c-2", severity: "crit", file: "z.sh", line: 1 }),
    finding({ id: "c-3", severity: "sug", file: "q.sh", line: 4, text: "polish this" }), finding({ id: "c-4", severity: "imp", file: "r.sh", line: 4, dispositioned: true })]);
  assert.deepEqual(out.agreed.map((f) => f.id).sort(), ["c-1", "g-1"]);
  assert.deepEqual(out.singletons.map((f) => f.id), ["c-2"]);
  assert.deepEqual(out.advisory.map((f) => f.id), ["c-3"]);
  assert.ok(!out.singletons.some((f) => f.id === "c-4"));
});

const classWithGlob = catalog.classes.find((c) => c.match && (c.globs || []).length);
function escapeLedger(finding0, amends) {
  const l = newLedger();
  la(l, ["finding", "--branch", "other-branch", "--head", "d".repeat(40), "--model", "codex", "--id", "esc-1", "--severity", "imp", "--file", finding0.file, "--line", "3", "--verdict", "", "--text", finding0.text]);
  for (const a of amends) la(l, ["amend", "--branch", "other-branch", "--head", "d".repeat(40), "--id", "esc-1", ...a]);
  return rowsOf(l);
}
row("QP11 retained: a class-attributed suggestion of an escaped class is retained with basis class:<id>; a later hardening amend makes it advisory", () => {
  assert.ok(classWithGlob, "the catalog has a class with globs and a match");
  const g = classWithGlob.globs[0].replace(/\*\*\//g, "").replace(/\*/g, "x").replace(/\?/g, "x");
  const claimText = "carries the pattern " + (classWithGlob.example || "");
  let sample = null;
  for (const t of [classWithGlob.example, classWithGlob.match.replace(/[\\^$.*+?()[\]{}|]/g, ""), claimText]) {
    if (typeof t !== "string" || !t) continue;
    try { if (new RegExp(classWithGlob.match, "i").test(t)) { sample = t; break; } } catch { /* try the next */ }
  }
  if (!sample) sample = classWithGlob.match;
  const f = { file: g, text: sample };
  const rows = escapeLedger(f, [["--set", "fu_class=escape", "--set", "class=" + classWithGlob.id, "--reason", "it escaped"]]);
  const sug = finding({ id: "s-1", severity: "sug", file: f.file, text: f.text + " (a different wording on a later review)" });
  const out = splitOf([sug], rows);
  assert.equal(out.retained.length, 1, JSON.stringify(out));
  assert.equal(out.retained[0].basis, "class:" + classWithGlob.id);
  assert.equal(out.advisory.length, 0);
  const down = escapeLedger(f, [["--set", "fu_class=escape", "--set", "class=" + classWithGlob.id, "--reason", "it escaped"], ["--set", "fu_class=hardening", "--set", "fu_why=no-check", "--reason", "downgraded"]]);
  const out2 = splitOf([sug], down);
  assert.equal(out2.retained.length, 0);
  assert.equal(out2.advisory.length, 1);
});
row("QP11 retained: a suggestion whose slug-free key equals an escape finding's is retained with basis claim", () => {
  const f = { file: "unclassified/zzz.txt", text: "the guard skips the empty case" };
  const rows = escapeLedger(f, [["--set", "fu_class=escape", "--set", "class=new:zzz", "--reason", "it escaped"]]);
  const out = splitOf([finding({ id: "s-2", slug: "gemini-api", severity: "sug", file: "unclassified/zzz.txt", line: 9, text: f.text })], rows);
  assert.equal(out.retained.length, 1, JSON.stringify(out));
  assert.equal(out.retained[0].basis, "claim");
});
row("QP11 retained: a suggestion of a catalog class with no escape on record is advisory", () => {
  const f = { file: classWithGlob.globs[0].replace(/\*\*\//g, "").replace(/\*/g, "x"), text: classWithGlob.match };
  const out = splitOf([finding({ id: "s-3", severity: "sug", file: f.file, text: f.text })], []);
  assert.equal(out.retained.length, 0);
  assert.equal(out.advisory.length, 1);
});

row("QP12 parseVerdicts: CONFIRM and REFUTE lines; duplicates, unknown ids and malformed lines give nothing", () => {
  const text = ["CONFIRM a1", "REFUTE a2 src/x.sh:12 `if [ -z \"$x\" ]` — the guard on $x handles the empty case the claim names", "CONFIRM a3", "REFUTE a3 src/x.sh:3 some quote here — reason reason reason", "CONFIRM zz", "REFUTE a4 broken line"].join("\n");
  const v = P.parseVerdicts(text, ["a1", "a2", "a3", "a4"]);
  assert.deepEqual(Object.keys(v).sort(), ["a1", "a2"]);
  assert.equal(v.a1.verdict, "confirm");
  assert.equal(v.a2.file, "src/x.sh");
  assert.equal(v.a2.line, 12);
  assert.equal(v.a2.quote, 'if [ -z "$x" ]');
  const r = cli(["verdicts", "--ids", "a1,a2"], {}, "CONFIRM a1\nCONFIRM a2\nCONFIRM a2\n");
  assert.deepEqual(Object.keys(json(r).verdicts), ["a1"]);
});

row("QP19 parseVerdicts keeps a separator dash inside a wrapped quote", () => {
  const v = P.parseVerdicts('REFUTE a2 src/x.sh:12 "if x — y then z" — the guard on x covers the case the claim names', ["a2"]);
  assert.equal(v.a2.quote, "if x — y then z");
  assert.equal(v.a2.reason, "the guard on x covers the case the claim names");
});
const registryTree = (name, main, disk) => {
  const dir = path.join(W, name);
  const g = (args) => sh("git", ["-C", dir, "-c", "user.name=t", "-c", "user.email=t@t.test", "-c", "commit.gpgsign=false", ...args]);
  const put = (slugs) => {
    for (const [where, slug] of Object.entries(slugs)) fs.writeFileSync(path.join(dir, "scripts", where, "critics.json"), JSON.stringify({ panel: [{ slug }] }));
  };
  for (const d of ["lib", "cr", "handover"]) fs.mkdirSync(path.join(dir, "scripts", d), { recursive: true });
  fs.copyFileSync(path.join(LIB, "critics-config.sh"), path.join(dir, "scripts", "lib", "critics-config.sh"));
  put(main);
  assert.equal(g(["init", "-q", "-b", "main"]).rc, 0);
  assert.equal(g(["add", "-A"]).rc, 0);
  assert.equal(g(["commit", "-q", "-m", "c"]).rc, 0);
  for (const where of Object.keys(main)) fs.rmSync(path.join(dir, "scripts", where, "critics.json"));
  put(disk);
  return dir;
};
const namedFile = (dir) => JSON.parse(sh("bash", ["-c", '. "$1/scripts/lib/critics-config.sh" && critics_config_resolve "$1/scripts/cr"', "_", dir], { CRITICS_LOCAL_JSON: "/dev/null/no-overlay" }).out).files.base;
const branchList = { cr: "branch-old", handover: "branch-new" };
for (const [name, main, slug, place] of [
  ["only the old place", { cr: "old" }, "old", "cr"],
  ["only the new place", { handover: "new" }, "new", "handover"],
  ["both places", { cr: "old", handover: "new" }, "new", "handover"],
]) {
  row(`QP20 main holds ${name}: the resolver and the base registry read the same list`, () => {
    const dir = registryTree("main-" + name.replace(/ /g, "-"), main, branchList);
    assert.equal(P.baseRegistry(dir).panel[0].slug, slug);
    assert.ok(namedFile(dir).endsWith(`/scripts/${place}/critics.json@main`), namedFile(dir));
  });
}
row("QP20 with no list on main the new place wins on disk too", () => {
  const dir = registryTree("disk-both", {}, branchList);
  assert.equal(P.baseRegistry(dir).panel[0].slug, "branch-new");
  assert.ok(namedFile(dir).endsWith("/handover/critics.json"), namedFile(dir));
});

row("QP19 a malformed overlay does not make the base registry unreadable", () => {
  withRegistry(REG(), null, () => {
    fs.writeFileSync(overlayPath, "{not json");
    assert.deepEqual(P.baseRegistry(path.join(HERE, "..", "..")).panel.map((r) => r.slug), ["codex", "coderabbit"]);
  });
});
row("QP19 a gemini budget must be a positive whole-cent amount", () => {
  for (const bad of [0.005, 0, -1, "1"]) {
    assert.throws(() => ctxOf(CRITICS([codex()], [gemini({ max_budget_usd: bad })])), P.ConfigError, String(bad));
  }
  for (const good of [1, 1.5, 0.01]) assert.doesNotThrow(() => ctxOf(CRITICS([codex()], [gemini({ max_budget_usd: good })])), String(good));
});
row("QP19 a branchless escape amend reaches a branch-scoped finding in either row order", () => {
  const H = "d".repeat(40);
  const finding = { kind: "finding", branch: "feat/p", head: H, finding_id: "x-1", file: "unclassified/zzz.txt", text: "the guard skips the empty case", severity: "sug" };
  const amend = { kind: "amend", branch: "", target_head: H, finding_id: "x-1", set: { fu_class: "escape" } };
  const branchAmend = { kind: "amend", branch: "feat/p", target_head: H, finding_id: "x-1", set: { fu_class: "hardening" } };
  assert.equal(P.escapeClasses([finding, amend], { classes: [] }).claims.length, 1);
  assert.equal(P.escapeClasses([amend, finding], { classes: [] }).claims.length, 1);
  assert.equal(P.escapeClasses([finding, branchAmend, amend], { classes: [] }).claims.length, 0);
});
row("QP12 a large verdicts answer reaches a slow pipe reader whole", () => {
  const ids = Array.from({ length: 6000 }, (_, i) => "a" + i);
  const input = ids.map((i) => "CONFIRM " + i).join("\n") + "\n";
  const want = ('{"verdicts":{' + ids.map((i) => JSON.stringify(i) + ':{"verdict":"confirm"}').join(",") + "}}").length + 1;
  const r = sh("bash", ["-c", 'node "$0" verdicts --ids "$1" | { sleep 1; wc -c; }', CLI, ids.join(",")], {}, input);
  assert.equal(Number(r.out.trim()), want);
});

const head = ["#!/bin/sh", "set -u", "a=1", "b=2", "c=3", 'if [ -z "$mode" ]; then', "  echo none", "fi", "d=4", "e=5", "f=6"].join("\n");
const fnd = { file: "src/x.sh", line: 6, text: "parseMode skips the empty-mode guard in src/x.sh" };
const ref = (o) => Object.assign({ file: "src/x.sh", line: 6, quote: 'if [ -z "$mode" ]; then', reason: "parseMode is guarded by the empty check on the mode variable right here" }, o);
row("QP13 quoteOk / reasonOk accept a proper refutation", () => {
  assert.equal(P.quoteOk(head, fnd, ref()).ok, true);
  assert.equal(P.quoteOk(head, fnd, ref({ line: 8, quote: "echo none fi d=4 e=5" })).ok, true);
  assert.equal(P.reasonOk(fnd, ref()).ok, true);
});
function quoteBad(label, why, f, r, text) {
  row("QP14 refused: " + label, () => {
    const q = P.quoteOk(text === undefined ? head : text, f, r);
    assert.equal(q.ok, false);
    assert.equal(q.why, why);
  });
}
quoteBad("4 lines away", "quote-not-near", fnd, ref({ line: 1, quote: 'if [ -z "$mode" ]; then' }));
quoteBad("41 lines from the finding", "too-far-from-finding", fnd, ref({ line: 47 }));
quoteBad("another file", "other-file", fnd, ref({ file: "src/y.sh" }));
quoteBad("an 11-character quote", "quote-short", fnd, ref({ quote: "echo none a" }));
row("QP14 refused: a quote present only in the working tree, through the quote-check CLI", () => {
  const dir = path.join(W, "qc");
  fs.mkdirSync(path.join(dir, "src"), { recursive: true });
  const g = (args) => sh("git", ["-C", dir, "-c", "user.name=t", "-c", "user.email=t@t.test", "-c", "commit.gpgsign=false", ...args]);
  assert.equal(g(["init", "-q"]).rc, 0);
  fs.writeFileSync(path.join(dir, "src", "x.sh"), head + "\n");
  assert.equal(g(["add", "src/x.sh"]).rc, 0);
  assert.equal(g(["commit", "-q", "-m", "c"]).rc, 0);
  const sha = g(["rev-parse", "HEAD"]).out.trim();
  fs.writeFileSync(path.join(dir, "src", "x.sh"), head.replace('if [ -z "$mode" ]; then', "working tree only text here") + "\n");
  const check = (r) => json(cli(["quote-check", "--root", dir, "--head", sha, "--finding", JSON.stringify(fnd), "--refutation", JSON.stringify(r)]));
  const bad = check(ref({ quote: "working tree only text here" }));
  assert.equal(bad.ok, false);
  assert.equal(bad.why, "quote-not-near");
  assert.equal(check(ref()).ok, true);
});
quoteBad("a cited file missing at the head", "file-missing", fnd, ref(), null);
quoteBad("a finding with an empty file", "no-location", { file: "", line: 6, text: "t" }, ref());
quoteBad("a finding with an empty line", "no-location", { file: "src/x.sh", line: "", text: "t" }, ref());
quoteBad("a finding with a non-integer line", "no-location", { file: "src/x.sh", line: "abc", text: "t" }, ref());
function reasonBad(label, why, r, f) {
  row("QP14 refused: " + label, () => {
    const q = P.reasonOk(f || fnd, r);
    assert.equal(q.ok, false);
    assert.equal(q.why, why);
  });
}
reasonBad("an empty reason", "reason-empty", ref({ reason: "" }));
reasonBad("a reason equal to the quote", "reason-short", ref({ reason: 'if [ -z "$mode" ]; then' }));
reasonBad("a 19-character reason", "reason-short", ref({ reason: "parseMode is fine." }));
reasonBad("a reason contained in the finding's text", "reason-in-finding", ref({ reason: "skips the empty-mode guard in src" }), { file: "src/x.sh", line: 6, text: "parseMode skips the empty-mode guard in src/x.sh today and tomorrow" });
reasonBad("a long generic reason naming nothing from the finding", "reason-generic", ref({ reason: "this seems wrong because surrounding handling covers every possible situation anyway" }));

row("QP15 the module and the CLI forms agree on candidates and the retained suggestion", () => {
  const ctx = ctxOf();
  const ctxFile = tmpfile("ctx.json", JSON.stringify(ctx));
  const viaModule = P.candidates(ctx, [{ slug: "codex", responding_model: "gemini-4-neon" }]);
  const viaCli = json(cli(["candidates", "--context", ctxFile, "--accepted", "codex=gemini-4-neon"])).candidates;
  assert.deepEqual(viaCli, viaModule);
  assert.ok(!viaCli.some((c) => c.slug === "codex" || c.family === "google"));
  const f = { file: "unclassified/zzz.txt", text: "the guard skips the empty case" };
  const rows = escapeLedger(f, [["--set", "fu_class=escape", "--set", "class=new:zzz", "--reason", "it escaped"]]);
  const ledgerFile = newLedger();
  fs.writeFileSync(ledgerFile, rows.map((r) => JSON.stringify(r)).join("\n") + "\n");
  const findings = tmpfile("findings.json", JSON.stringify([finding({ id: "s-9", severity: "sug", file: f.file, line: 4, text: f.text })]));
  const out = json(cli(["split", "--findings", findings, "--accepted", "codex,gemini-api", "--ledger", ledgerFile, "--catalog", catalogFile]));
  assert.equal(out.retained.length, 1);
  assert.equal(out.advisory.length, 0);
});

row("QP16 pair rows leave the review-round give-back unchanged", () => {
  const out = [];
  for (const withPair of [false, true]) {
    const dir = path.join(W, "gb-" + (withPair ? "pair" : "plain"));
    fs.mkdirSync(dir, { recursive: true });
    const g = (args, env) => sh("git", ["-C", dir, ...args], env);
    g(["init", "-q"]); g(["config", "user.email", "t@t.test"]); g(["config", "user.name", "t"]); g(["config", "commit.gpgsign", "false"]);
    fs.writeFileSync(path.join(dir, "f.txt"), "base\n"); g(["add", "f.txt"]); g(["commit", "-q", "-m", "base"]);
    g(["checkout", "-q", "-b", "gb"]);
    const heads = [];
    for (let i = 0; i < 4; i++) { fs.appendFileSync(path.join(dir, "f.txt"), "w" + i + "\n"); g(["commit", "-q", "-am", "w" + i]); heads.push(g(["rev-parse", "HEAD"]).out.trim()); }
    const ledger = path.join(dir, ".git", "cr-critic-scores.jsonl");
    fs.writeFileSync(ledger, "");
    const rr = (args) => sh("bash", [path.join(HERE, "review-round.sh"), ...args], { CR_LEDGER: ledger }, "");
    const run = (args) => { const r = sh("bash", ["-c", 'cd "$1" && shift && exec bash "$@"', "_", dir, path.join(HERE, "review-round.sh"), ...args], { CR_LEDGER: ledger }); return r; };
    const av = (h, model, status, reason) => la(ledger, ["avail", "--branch", "gb", "--head", h, "--model", model, "--status", status, ...(reason ? ["--reason", reason] : [])]);
    run(["start", "--branch", "gb", "--head", heads[0]]); av(heads[0], "codex", "ok");
    run(["start", "--branch", "gb", "--head", heads[1]]); av(heads[1], "codex", "ok");
    const s3 = run(["start", "--branch", "gb", "--head", heads[2]]);
    assert.equal(s3.rc, 0, "round 3 start: " + s3.err);
    av(heads[2], "codex", "unavailable", "generic-rc-1"); av(heads[2], "claude", "ok");
    if (withPair) la(ledger, ["pair", "--branch", "gb", "--head", heads[2], "--run", RUN, "--scope", "refused", "--result", "incomplete", "--reason", "unfinished"]);
    const ab = run(["abort", "--unanswered", "--branch", "gb", "--head", heads[2], "--evidence", "codex:generic-rc-1"]);
    const rounds = path.join(dir, ".git", "cr-review-rounds");
    const read = (f) => { try { return fs.readFileSync(path.join(rounds, "gb." + f), "utf8"); } catch { return "<absent>"; } };
    out.push({ rc: ab.rc, round: read("round"), head: read("head").replace(heads[1], "H1").replace(heads[0], "H0") });
  }
  assert.equal(out[0].rc, 0, JSON.stringify(out[0]));
  assert.deepEqual(out[1], out[0]);
});

row("QP17 repeated runs on one head", () => {
  const base = () => { const ctx = ctxOf(); const l = newLedger(); ran(l, ctx, "codex", "gpt-6.2-sol"); ran(l, ctx, "gemini-api", "gemini-4-neon"); pairRow(l, ctx, {}); return { ctx, l }; };
  let f = base();
  ran(f.l, f.ctx, "codex", "gpt-6.2-sol", { run: RUN2 }); ran(f.l, f.ctx, "gemini-api", "gemini-4-neon", { run: RUN2 });
  assert.equal(state(f.l, f.ctx).state, "met", "(a) identical second run, no pair row");
  f = base();
  la(f.l, ["avail", "--branch", BR, "--head", HEAD, "--model", "codex", "--status", "unavailable", "--reason", "record-failed"]);
  assert.equal(state(f.l, f.ctx).state, "incomplete", "(b) a second run's record-failed");
  f = base();
  la(f.l, ["pair", "--branch", BR, "--head", HEAD, "--run", RUN2, "--scope", "blast", "--result", "incomplete", "--reason", "config-error"]);
  assert.equal(state(f.l, f.ctx).state, "incomplete", "(c) a later incomplete row decides");
  f = base();
  ran(f.l, f.ctx, "codex", "gpt-6.1", { run: RUN2 });
  assert.equal(state(f.l, f.ctx).state, "met", "(d) a second run answered through another model");
  pairRow(f.l, f.ctx, { run: RUN2, first: { slug: "codex", responding_model: "gpt-6.1", family: "openai" }, second: { slug: "gemini-api", responding_model: "gemini-4-neon", family: "google" } });
  assert.equal(state(f.l, f.ctx).state, "incomplete", "(e) the new row names a second member with no run-2 attempt");
  ran(f.l, f.ctx, "gemini-api", "gemini-4-neon", { run: RUN2 });
  assert.equal(state(f.l, f.ctx).state, "met", "(e) met on run 2's evidence");
  f = base();
  pairRow(f.l, f.ctx, { first: { slug: "codex", responding_model: "gpt-9", family: "openai" } });
  assert.equal(state(f.l, f.ctx).state, "incomplete", "(f) a pair row naming a model no attempt carries");
});

row("QP18 the closed reason table", () => {
  const text = fs.readFileSync(path.join(HERE, "failure-classify.sh"), "utf8");
  const words = new Set();
  for (const m of text.matchAll(/echo "?([a-z0-9-]+?)(?:-\$\{_cf_rc\})?"?[;\s]/g)) if (/^[a-z]/.test(m[1]) && m[1] !== "n") words.add(m[1]);
  const expect = ["timeout", "usage-error", "critic-skipped", "critic-broke", "quota-5h", "quota-long", "rate-limit", "auth", "http-4xx", "http-5xx", "upstream-error", "malformed-output", "empty-response", "generic-rc", "codex-dispatch-refused", "panel-deadline"];
  for (const w of expect) assert.ok(words.has(w), "the classifier no longer prints " + w);
  const known = new Set(["timeout", "usage-error", "critic-skipped", "critic-broke", "hermes-gateway-down", "quota-5h", "quota-long", "rate-limit", "auth", "http-4xx", "http-5xx", "upstream-error", "malformed-output", "empty-response", "generic-rc", "codex-dispatch-refused", "panel-deadline", "echo", "return"]);
  for (const w of words) assert.ok(known.has(w), "the classifier prints " + w + " but the table does not name it");
  const all = [...expect.filter((w) => w !== "generic-rc"), "generic-rc-3", "panel-deadline", "fallback-budget", "pair-reserve"];
  const lasting = all.filter((w) => P.reasonClass(w) === "lasting").sort();
  assert.deepEqual(lasting, ["auth", "quota-5h", "quota-long"]);
  for (const w of all) assert.ok(["lasting", "transient", "invalid"].includes(P.reasonClass(w)), w);
  assert.equal(P.reasonClass("hermes-gateway-down"), "transient", "a historical ledger row still parses");
  assert.equal(P.reasonClass("some-new-word"), "invalid");
  assert.equal(P.reasonClass("generic-rc-9"), "invalid");
});

row("the old place gives the same exports and the same command", () => {
  const old = path.join(HERE, "critic-pair.cjs");
  assert.equal(Object.keys(require(old)).join(" "), "declaredSingleFamily ConfigError context roles dispatch candidates outcome effective pairState agree escapeClasses "
    + "escapeClass escapeBasis split quoteOk reasonOk parseVerdicts baseRegistry reasonClass parseScope");
  assert.equal(require(old).baseRegistry, P.baseRegistry);
  const run = (f, ...args) => { const r = cp.spawnSync(process.execPath, [f, ...args], { encoding: "utf8" }); return [r.status, r.stdout, r.stderr]; };
  assert.notEqual(run(CLI, "no-such-command")[0], 0);
  assert.deepEqual(run(old, "no-such-command"), run(CLI, "no-such-command"));
  const ctx = ctxOf();
  const job = ["candidates", "--context", tmpfile("ctx.json", JSON.stringify(ctx)), "--accepted", "codex=gemini-4-neon"];
  assert.deepEqual(run(CLI, ...job), [0, JSON.stringify({ candidates: P.candidates(ctx, [{ slug: "codex", responding_model: "gemini-4-neon" }]) }) + "\n", ""]);
  assert.deepEqual(run(old, ...job), run(CLI, ...job));
});

row("codex-dispatch-refused is in the INVALID set", () => {
  const src = fs.readFileSync(path.join(HERE, "..", "handover", "critic-pair.cjs"), "utf8");
  const set = src.match(/const INVALID = new Set\(\[[^\]]*\]\)/);
  assert.ok(set && set[0].includes('"codex-dispatch-refused"'));
});

console.log(n + " rows, " + fails + " failed");
process.exit(fails ? 1 : 0);
JS
echo "ALL PASS"
