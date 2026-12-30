#!/usr/bin/env node
// test-egress-matrix.mjs — invariant checks for scripts/guardrails/egress-matrix.json
// Run: node scripts/guardrails/test-egress-matrix.mjs
//
// evaluate() below is also the REFERENCE semantics for consumers
// first-match-wins over `rules`, '*' wildcards, then `default`;
// `conditional` is allow-only-under-condition; `pending-operator` IS a deny.
// Consumers MUST treat `conditional` as deny unless they positively verify
// the rule's prose `condition` — "anything not deny" is NOT allow.
// An unrecognized verdict string normalizes to deny (fail-closed).
// `allow+log` collapses to effective "allow" but rule.verdict retains
// "allow+log": consumers MUST honor its ledger obligation (a JSONL line per
// run — see semantics.verdicts in the JSON), not just the allow.
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import * as ev from "./egress-matrix-eval.mjs";

const evaluatePolicy = ev.evaluate;
const GRANTED = [
  ["salus", "google-gemini-api", "inference"],
  ["salus", "google-gemini-batch", "inference"],
  ["salus", "google-colab", "inference"],
  ["gmail", "google-antigravity", "inference"],
  ["gmail", "google-gemini-api", "inference"],
  ["gmail", "google-gemini-batch", "inference"],
  ["gmail", "google-colab", "inference"],
  ["voice-audio", "google-antigravity", "stt"],
  ["voice-audio", "google-antigravity", "inference"],
  ["voice-audio", "google-gemini-api", "stt"],
  ["voice-audio", "google-gemini-api", "inference"],
  ["voice-audio", "google-gemini-batch", "stt"],
  ["voice-audio", "google-gemini-batch", "inference"],
  ["voice-audio", "google-colab", "stt"],
  ["voice-audio", "google-colab", "inference"],
];
const GRANTED_SET = new Set(GRANTED.map(([c, p, u]) => `${c} x ${p} x ${u}`));
const isGranted = (c, p, u) => GRANTED_SET.has(`${c} x ${p} x ${u}`);
const isSalusRead = (p, u) => p === "xai-grokbot" && u === "luna-mcp-read";

const matrixPath = join(dirname(fileURLToPath(import.meta.url)), "egress-matrix.json");
const m = JSON.parse(readFileSync(matrixPath, "utf8"));

function evaluate(corpus, provider, purpose) {
  for (const r of m.rules) {
    const hit =
      (r.corpus === "*" || r.corpus === corpus) &&
      (r.provider === "*" || r.provider === provider) &&
      (r.purpose === "*" || r.purpose === purpose);
    if (!hit) continue;
    const effective =
      r.verdict === "allow" ? "allow" :
      r.verdict === "allow+log" ? "allow" :
      r.verdict === "conditional" ? "conditional" :
      "deny";
    return { effective, rule: r };
  }
  return { effective: m.default, rule: null };
}

let failures = 0;
function assert(cond, msg) {
  if (!cond) { failures++; console.error(`FAIL: ${msg}`); }
}

function assertExplicitDeny(corpus, provider, purpose, msg) {
  const { effective, rule } = evaluate(corpus, provider, purpose);
  assert(effective === "deny", `${msg} — effective must be deny, got ${effective}`);
  assert(rule && rule.verdict === "deny" && rule.corpus === corpus &&
         rule.provider === provider && rule.purpose === purpose,
    `${msg} — must deny via an EXPLICIT ${corpus} x ${provider} x ${purpose} deny rule, not default-deny (got ${rule ? `${rule.corpus} x ${rule.provider} x ${rule.purpose} = ${rule.verdict}` : "default"})`);
}

const corpora = Object.keys(m.corpora);
const providers = Object.keys(m.providers);
const purposes = m.purposes;

assert(m.default === "deny", "default must be deny (fail-closed)");
assert(Array.isArray(m.rules) && m.rules.length > 0, "rules present");

for (const [i, r] of m.rules.entries()) {
  assert(r.corpus === "*" || corpora.includes(r.corpus), `rule[${i}] unknown corpus ${r.corpus}`);
  assert(r.provider === "*" || providers.includes(r.provider), `rule[${i}] unknown provider ${r.provider}`);
  assert(r.purpose === "*" || purposes.includes(r.purpose), `rule[${i}] unknown purpose ${r.purpose}`);
  assert(["allow", "allow+log", "conditional", "deny", "pending-operator"].includes(r.verdict),
    `rule[${i}] unknown verdict ${r.verdict}`);
  if (r.verdict === "conditional") assert(typeof r.condition === "string" && r.condition.length > 0,
    `rule[${i}] conditional without condition`);
  if (r.verdict === "pending-operator") assert(typeof r.decision_needed === "string",
    `rule[${i}] pending-operator without decision_needed`);
}

for (const p of providers) {
  for (const u of purposes) {
    const { effective, rule } = evaluate("salus", p, u);
    if (p === "local-ollama") {
      assert(effective === "conditional", `salus x ${p} x ${u} must be conditional (per-run opt-in), got ${effective}`);
    } else if (p === "ollama-cloud" && u === "extraction") {
      assert(effective === "conditional" && rule && rule.provider === "ollama-cloud" &&
        rule.corpus === "salus" && rule.hard === undefined,
        `salus x ${p} x ${u} must be conditional via its OWN ollama-cloud row (persisted opt-in), got ${effective}`);
    } else if (p === "openai-codex" && u === "inference") {
      assert(effective === "allow" && rule && rule.corpus === "salus" && rule.provider === "openai-codex" &&
        rule.purpose === "inference" && rule.hard === undefined,
        `salus x ${p} x ${u} must be allow via its OWN openai-codex row, got ${effective}`);
    } else if (p === "google-antigravity" && u === "inference") {
      assert(effective === "allow" && rule && rule.corpus === "salus" && rule.provider === "google-antigravity" &&
        rule.purpose === "inference" && rule.hard === undefined,
        `salus x ${p} x ${u} must be allow via its OWN google-antigravity row (Decision 1259), got ${effective}`);
    } else if (["anthropic", "cursor", "grok-harness", "copilot-cli"].includes(p) && u === "inference") {
      assert(effective === "allow" && rule && rule.corpus === "salus" && rule.provider === p &&
        rule.purpose === "inference" && rule.hard === undefined,
        `salus x ${p} x ${u} must be allow via its OWN ${p} row (decision 1375 R2), got ${effective}`);
    } else if (isSalusRead(p, u)) {
      assert(effective === "allow" && rule && rule.verdict === "allow+log" && rule.corpus === "salus" && rule.provider === p &&
        rule.purpose === u && rule.hard === undefined && /decision 2209/.test(rule.why),
        `salus x ${p} x ${u} must be allow+log via its OWN row citing decision 2209, got ${effective}`);
    } else if (isGranted("salus", p, u)) {
      assert(effective === "conditional" && rule && rule.corpus === "salus" && rule.provider === p &&
        rule.purpose === u && rule.grant === "egress.google_private_corpora_ok" && rule.hard === undefined,
        `salus x ${p} x ${u} must be conditional via its OWN granted row, got ${effective}`);
    } else if (p === "openrouter") {
      assert(effective === "deny", `salus x ${p} x ${u} must stay deny by default (configurable ≠ open), got ${effective}`);
      const wantHard = u === "embedding" || u === "rerank" || u === "query-expansion" ? true : undefined;
      assert(rule && rule.provider === "openrouter" && rule.hard === wantHard,
        `salus x ${p} x ${u} must deny via its OWN ${wantHard ? "hard" : "non-hard (operator-configurable, 2026-08-15 ruling)"} openrouter row, got ${rule ? `hard=${rule.hard}` : "default"}`);
    } else {
      assert(effective === "deny", `salus x ${p} x ${u} must be deny, got ${effective}`);
      assert(rule && rule.hard === true, `salus x ${p} x ${u} deny must be hard`);
    }
  }
}
const salusWildcard = m.rules.find(r => r.corpus === "salus" && r.provider === "*" && r.purpose === "*");
assert(salusWildcard && salusWildcard.verdict === "deny" && salusWildcard.hard === true,
  "salus x * x * wildcard deny must stay HARD (only the openrouter cell is configurable)");

for (const p of providers) {
  for (const u of purposes) {
    const { effective, rule } = evaluate("voice-audio", p, u);
    if (p === "local-speech") {
      if (u === "stt" || u === "tts") {
        assert(effective === "allow", `voice-audio x ${p} x ${u} must be allow (on-machine speech), got ${effective}`);
      } else {
        assert(effective === "deny", `voice-audio x ${p} x ${u} must be deny — local-speech is STT/TTS only, got ${effective}`);
      }
    } else if (isGranted("voice-audio", p, u)) {
      assert(effective === "conditional" && rule && rule.corpus === "voice-audio" && rule.provider === p &&
        rule.purpose === u && rule.grant === "egress.google_private_corpora_ok" && rule.hard === undefined,
        `voice-audio x ${p} x ${u} must be conditional via its OWN granted row, got ${effective}`);
    } else if (p === "openrouter") {
      assert(effective === "deny", `voice-audio x ${p} x ${u} must stay deny by default (configurable ≠ open), got ${effective}`);
      assert(rule && rule.provider === "openrouter" && rule.hard === undefined,
        `voice-audio x ${p} x ${u} must deny via its OWN non-hard openrouter row (operator-configurable, 2026-08-15 ruling), got ${rule ? `hard=${rule.hard}` : "default"}`);
    } else {
      assert(effective === "deny", `voice-audio x ${p} x ${u} must be deny, got ${effective}`);
      assert(rule && rule.hard === true, `voice-audio x ${p} x ${u} deny must be hard`);
    }
  }
}
const voiceWildcard = m.rules.find(r => r.corpus === "voice-audio" && r.provider === "*" && r.purpose === "*");
assert(voiceWildcard && voiceWildcard.verdict === "deny" && voiceWildcard.hard === true,
  "voice-audio x * x * wildcard deny must stay HARD (only the openrouter cell is configurable)");
assert(evaluate("voice-audio", "brand-new-provider", "stt").effective === "deny",
  "voice-audio must deny an unlisted provider");
assert(evaluate("salus", "local-speech", "stt").effective === "deny",
  "local-speech must NOT reach salus");
for (const c of ["luna-personal", "luna-clippings", "handover-state"]) {
  assert(evaluate(c, "local-speech", "stt").effective === "deny",
    `local-speech must not reach ${c} — it is an audio-only provider`);
}

for (const c of corpora) for (const u of purposes) {
  const { effective, rule } = evaluate(c, "google-gemini", u);
  assert(effective === "deny", `gemini must be denied for ${c} x ${u}`);
  assert(rule && rule.hard === true, `gemini deny for ${c} x ${u} must come from the hard rule`);
}

const unregisteredPurposes = ["batch", "eval", "fine-tuning", "unknown-purpose", ""];
for (const p of ["google-gemini-api", "google-gemini-batch", "openai-api", "google-colab"]) {
  const { effective, rule } = evaluate("himmel-code", p, "inference");
  assert(providers.includes(p) && effective === "allow" &&
    rule?.corpus === "himmel-code" && rule.provider === p && rule.purpose === "inference" &&
    evaluatePolicy(m, "himmel-code", p, "inference").verdict === "allow",
    `himmel-code x ${p} x inference requires a declared provider and its OWN explicit allow row`);

  for (const c of corpora.filter(c => c !== "himmel-code")) {
    for (const u of [...purposes, ...unregisteredPurposes]) {
      const denied = evaluate(c, p, u);
      if (isGranted(c, p, u)) {
        assert(denied.effective === "conditional" && denied.rule?.corpus === c &&
          denied.rule.provider === p && denied.rule.purpose === u &&
          denied.rule.grant === "egress.google_private_corpora_ok" && denied.rule.hard === undefined &&
          evaluatePolicy(m, c, p, u).verdict === "conditional",
          `${c} x ${p} x ${u} must be conditional via its OWN granted row`);
      } else {
        assert(denied.effective === "deny" && evaluatePolicy(m, c, p, u).verdict === "deny",
          `${c} x ${p} x ${u} must stay deny (only himmel-code is authorized)`);
        if (c === "salus" || c === "voice-audio") {
          assert(denied.rule?.hard === true, `${c} x ${p} x ${u} deny must stay hard`);
        }
      }
    }
  }
  for (const u of [...purposes.filter(u => u !== "inference"), ...unregisteredPurposes]) {
    if (p === "google-colab" && u === "training") continue;
    const denied = evaluate("himmel-code", p, u);
    assert(denied.effective === "deny" && denied.rule?.verdict === "deny" &&
      denied.rule.corpus === "himmel-code" && denied.rule.provider === p && denied.rule.purpose === "*" &&
      evaluatePolicy(m, "himmel-code", p, u).verdict === "deny",
      `himmel-code x ${p} x ${u} must use its OWN explicit fallback deny row`);
  }
  assert(evaluatePolicy(m, "unknown-corpus", p, "inference").verdict === "deny",
    `unknown corpus x ${p} x inference must fail closed`);
}
for (const c of ["salus", "voice-audio", "gmail", "adopter-repo", "unknown-corpus"]) {
  assert(evaluatePolicy(m, c, "unknown-provider", "inference").verdict === "deny",
    `${c} x unknown provider x inference must fail closed`);
}

const pendingRules = m.rules.filter(r => r.verdict === "pending-operator");
assert(pendingRules.length === 0, "expected ZERO pending-operator cells (the five 765 Alibaba cells were denied; update consciously if a new pending cell is added)");
for (const r of pendingRules) {
  const { effective, rule } = evaluate(r.corpus, r.provider, r.purpose);
  assert(effective === "deny" && rule?.verdict === "pending-operator",
    `pending cell ${r.corpus} x ${r.provider} x ${r.purpose} must evaluate deny via its own pending-operator rule (shadowed by an earlier rule?), got ${effective}/${rule?.verdict}`);
}

const enrichmentRule = m.rules.find(r =>
  r.corpus === "luna-personal" && r.provider === "deepseek" && r.purpose === "enrichment");
assert(enrichmentRule, "missing luna-personal x deepseek x enrichment rule (DeepSeek enrichment rule)");
assert(enrichmentRule.verdict === "deny",
  `enrichment cell must be deny post-ACME-1257 (DeepSeek de-listed), got ${enrichmentRule.verdict}`);

assert(evaluate("mystery-corpus", "mystery-provider", "mystery-purpose").effective === "deny",
  "fully unknown triple must fall through to default deny");
assert(evaluate("luna-personal", "brand-new-provider", "inference").effective === "deny",
  "unknown provider on a non-wildcard corpus must deny");
assert(evaluate("luna-personal", "deepseek", "unknown-purpose").effective === "deny",
  "unknown purpose must deny");
assert(evaluate("mystery-corpus", "google-gemini", "inference").effective === "deny",
  "unknown corpus x gemini must deny");

const conditionalRules = m.rules.filter(r => r.verdict === "conditional");
assert(conditionalRules.length >= 2, "expected the salus opt-in + the handover-state x openai-codex brief-scoped cell (the alibaba brief cell was denied; the zai-glm handover-brief + clippings-GLM cells were de-listed)");
for (const r of conditionalRules) {
  const probe = {
    corpus: r.corpus === "*" ? corpora[0] : r.corpus,
    provider: r.provider === "*" ? "local-ollama" : r.provider,
    purpose: r.purpose === "*" ? purposes[0] : r.purpose,
  };
  const { effective, rule } = evaluate(probe.corpus, probe.provider, probe.purpose);
  assert(effective === "conditional" && rule?.verdict === "conditional" && rule.condition === r.condition,
    `conditional cell ${probe.corpus} x ${probe.provider} x ${probe.purpose} must evaluate conditional via its own rule, got ${effective}/${rule?.verdict}`);
}

assert(evaluate("himmel-code", "brand-new-provider", "inference").effective === "allow",
  "himmel-code x * x * is the deliberate allow-all (change this test consciously if narrowing)");

assertExplicitDeny("luna-personal", "deepseek", "extraction",
  "luna-personal x deepseek x extraction — DeepSeek de-listed, was the reversed 2026-07-05 override");
assertExplicitDeny("handover-state", "deepseek", "extraction",
  "handover-state x deepseek x extraction — DeepSeek de-listed, was the reversed ratification");
assertExplicitDeny("luna-personal", "deepseek", "enrichment",
  "luna-personal x deepseek x enrichment — DeepSeek de-listed, was the reversed ratification");
assertExplicitDeny("handover-state", "alibaba", "inference",
  "handover-state x alibaba x inference — Alibaba de-listed; the brief-scoped worker cell is denied");
assertExplicitDeny("luna-personal", "alibaba", "embedding",
  "luna-personal x alibaba x embedding — Alibaba de-listed, 765 pilot not pursued");
assertExplicitDeny("luna-personal", "zai-glm", "extraction",
  "luna-personal x zai-glm x extraction — GLM lane dropped, was the reversed ratification");
assertExplicitDeny("luna-personal", "zai-glm", "enrichment",
  "luna-personal x zai-glm x enrichment — GLM lane dropped, was the reversed ratification");
assertExplicitDeny("luna-clippings", "zai-glm", "extraction",
  "luna-clippings x zai-glm x extraction — GLM lane dropped; the narrow G2.3 ladder exception is denied");
assertExplicitDeny("handover-state", "zai-glm", "inference",
  "handover-state x zai-glm x inference — GLM lane dropped; the brief-scoped worker cell is denied");
assert(evaluate("himmel-code", "zai-glm", "inference").effective === "allow",
  "himmel-code x zai-glm stays allow — de-listing is for private-content egress, not public code (wildcard)");
assert(evaluate("handover-state", "openai-codex", "inference").rule?.verdict === "allow",
  "handover-state x openai-codex x inference is the allow-all row since the 2026-11-28 ruling (the zai-glm de-listing still must not touch the codex worker cell)");
assert(evaluate("luna-personal", "moonshot", "extraction").rule === null,
  "luna-personal x moonshot x extraction must fall through to DEFAULT deny (kimi/moonshot retired)");
assert(evaluate("luna-personal", "moonshot", "extraction").effective === "deny",
  "luna-personal x moonshot x extraction must deny (kimi/moonshot retired)");
assert(evaluate("luna-clippings", "moonshot", "extraction").rule === null,
  "luna-clippings x moonshot x extraction must fall through to DEFAULT deny (kimi/moonshot retired)");
assert(evaluate("luna-clippings", "moonshot", "extraction").effective === "deny",
  "luna-clippings x moonshot x extraction must deny (kimi/moonshot retired)");
assert(evaluate("luna-personal", "moonshot", "enrichment").effective === "deny",
  "luna-personal x moonshot x enrichment must stay denied (unratified purpose)");
assert(evaluate("salus", "moonshot", "extraction").effective === "deny",
  "salus x moonshot x extraction must be hard denied");
assert(evaluate("himmel-code", "openai-codex", "inference").effective === "allow",
  "himmel-code x codex impl lane must stay allowed");
assert(evaluate("himmel-code", "deepseek", "extraction").effective === "allow",
  "himmel-code x deepseek extraction stays public-code wildcard allow; inference is station-gated");
assert(evaluate("luna-personal", "zai-glm", "inference").rule === null,
  "luna-personal x zai-glm x inference must still fall through to DEFAULT deny — the ACME-2224 de-listing adds explicit deny rows only for the four cells that were open, it does not invent new rows");
assert(evaluate("luna-personal", "deepseek", "embedding").effective === "deny",
  "luna-personal x deepseek x embedding must deny (DeepSeek de-listed; no embedding cell existed anyway)");
assert(evaluate("handover-state", "openai-codex", "embedding").effective === evaluate("handover-state", "anthropic", "embedding").effective,
  "handover-state x openai-codex x embedding follows anthropic since the 2026-11-28 ruling (full himmel parity)");

for (const c of ["luna-personal", "luna-clippings", "salus"]) {
  const { effective, rule } = evaluate(c, "openai-codex", "inference");
  const wantPurpose = c === "salus" ? "inference" : "*";
  assert(effective === "allow" && rule && rule.corpus === c && rule.provider === "openai-codex" && rule.purpose === wantPurpose,
    `${c} x openai-codex x inference must be allow via its OWN row, got ${effective}`);
  for (const u of purposes.filter(x => x !== "inference"))
    assert(evaluate(c, "openai-codex", u).effective === (c === "salus" ? "deny" : "allow"),
      `${c} x openai-codex x ${u} must be ${c === "salus" ? "deny (salus is inference-only)" : "allow (parity with anthropic)"}`);
  for (const p of ["deepseek", "zai-glm", "openrouter", "alibaba"])
    assert(evaluate(c, p, "inference").effective === "deny", `${c} x ${p} x inference must stay deny (only codex was ruled in)`);
}

assert(m.providers.jina && m.providers.jina.region.startsWith("EU"),
  "jina must be declared as a provider with an EU region");
for (const c of ["luna-personal", "luna-clippings", "himmel-code"]) {
  for (const u of ["embedding", "rerank"]) {
    const { effective, rule } = evaluate(c, "jina", u);
    assert(effective === "allow" && rule && rule.corpus === c && rule.provider === "jina" && rule.purpose === u &&
      rule.hard === undefined,
      `${c} x jina x ${u} must be allow via its OWN row, got ${effective}`);
  }
}
for (const c of ["luna-personal", "luna-clippings", "himmel-code"])
  for (const u of purposes.filter(x => x !== "embedding" && x !== "rerank"))
    assert(evaluate(c, "jina", u).effective === "deny", `${c} x jina x ${u} must stay deny (embedding and rerank only; himmel-code needs its own jina deny ahead of the wildcard allow)`);
for (const c of ["handover-state", "voice-audio", "worker-failure-metadata", "mcp-tool-catalog"])
  for (const u of ["embedding", "rerank"])
    assert(evaluate(c, "jina", u).effective === "deny", `${c} x jina x ${u} must stay deny (not ruled in)`);
for (const u of purposes) {
  const { effective, rule } = evaluate("salus", "jina", u);
  assert(effective === "deny" && rule && rule.corpus === "salus" && rule.provider === "*" && rule.hard === true,
    `salus x jina x ${u} must deny via the HARD salus wildcard, got ${effective}`);
}

const qmdJinaCorpora = ["operator-repos", "jira-mirror", "roadmap-plan", "skill-index"];
for (const c of qmdJinaCorpora) {
  assert(m.corpora[c], `corpus ${c} must be declared (qmd collection mapping)`);
  for (const u of ["embedding", "rerank"]) {
    const { effective, rule } = evaluate(c, "jina", u);
    assert(effective === "allow" && rule && rule.corpus === c && rule.provider === "jina" && rule.purpose === u &&
      rule.hard === undefined,
      `${c} x jina x ${u} must be allow via its OWN row, got ${effective}`);
  }
  for (const u of purposes.filter(x => x !== "embedding" && x !== "rerank"))
    assert(evaluate(c, "jina", u).effective === "deny", `${c} x jina x ${u} must stay deny (embedding and rerank only)`);
}
for (const u of purposes)
  assert(evaluate("salus", "jina", u).effective === "deny" && evaluate("salus", "jina", u).rule?.hard === true,
    `salus x jina x ${u} must stay HARD deny after the jina qmd-corpus rows`);
const firstSalusHard = m.rules.findIndex(r => r.corpus === "salus" && r.provider === "*" && r.purpose === "*" && r.hard === true);
const firstJinaAllow = m.rules.findIndex(r => r.provider === "jina" && r.verdict === "allow");
assert(firstSalusHard >= 0 && firstSalusHard < firstJinaAllow, "the salus hard wildcard must precede every jina allow row");

const qmdOpenRouterCorpora = ["himmel-code", "luna-personal", "luna-clippings", ...qmdJinaCorpora];
for (const c of qmdOpenRouterCorpora)
  for (const u of ["embedding", "rerank"]) {
    const { effective, rule } = evaluate(c, "openrouter", u);
    assert(effective === "allow" && rule && rule.corpus === c && rule.provider === "openrouter" && rule.purpose === u &&
      rule.hard === undefined,
      `${c} x openrouter x ${u} must be allow via its OWN row, got ${effective}`);
  }
for (const c of ["luna-personal", "luna-clippings"])
  for (const u of purposes.filter(x => x !== "embedding" && x !== "rerank" && x !== "query-expansion"))
    assert(evaluate(c, "openrouter", u).effective === "deny", `${c} x openrouter x ${u} must stay deny (embedding, rerank and query-expansion only)`);
for (const c of ["handover-state", "voice-audio"])
  for (const u of ["embedding", "rerank"])
    assert(evaluate(c, "openrouter", u).effective === "deny", `${c} x openrouter x ${u} must stay deny (not a qmd corpus)`);
for (const u of ["embedding", "rerank"]) {
  const { effective, rule } = evaluate("salus", "openrouter", u);
  assert(effective === "deny" && rule && rule.corpus === "salus" && rule.provider === "openrouter" && rule.purpose === u && rule.hard === true,
    `salus x openrouter x ${u} must be HARD deny via its OWN row, got ${effective}`);
}
const firstSalusOrHard = m.rules.findIndex(r => r.corpus === "salus" && r.provider === "openrouter" && r.hard === true);
const firstOrAllow = m.rules.findIndex(r => r.provider === "openrouter" && r.verdict === "allow" && (r.purpose === "embedding" || r.purpose === "rerank"));
assert(firstSalusOrHard >= 0 && firstOrAllow >= 0 && firstSalusOrHard < firstOrAllow,
  "the salus x openrouter hard rows must precede every openrouter embedding/rerank allow row");

for (const c of qmdOpenRouterCorpora) {
  const { effective, rule } = evaluate(c, "openrouter", "query-expansion");
  assert(effective === "allow" && rule && rule.corpus === c && rule.provider === "openrouter" && rule.purpose === "query-expansion" &&
    rule.hard === undefined,
    `${c} x openrouter x query-expansion must be allow via its OWN row, got ${effective}`);
}
for (const c of ["handover-state", "voice-audio"])
  assert(evaluate(c, "openrouter", "query-expansion").effective === "deny", `${c} x openrouter x query-expansion must stay deny (not a qmd corpus)`);
{
  const { effective, rule } = evaluate("salus", "openrouter", "query-expansion");
  assert(effective === "deny" && rule && rule.corpus === "salus" && rule.provider === "openrouter" && rule.purpose === "query-expansion" && rule.hard === true,
    `salus x openrouter x query-expansion must be HARD deny via its OWN row, got ${effective}`);
}
const firstOrQeAllow = m.rules.findIndex(r => r.provider === "openrouter" && r.verdict === "allow" && r.purpose === "query-expansion");
const firstSalusQeHard = m.rules.findIndex(r => r.corpus === "salus" && r.provider === "openrouter" && r.purpose === "query-expansion" && r.hard === true);
assert(firstSalusQeHard >= 0 && firstOrQeAllow >= 0 && firstSalusQeHard < firstOrQeAllow,
  "the salus x openrouter query-expansion hard row must precede every openrouter query-expansion allow row");

function assertOpenRouterCell(corpus, purpose, wantVerdict, wantHard, msg) {
  const { effective, rule } = evaluate(corpus, "openrouter", purpose);
  assert(effective === wantVerdict, `${msg} — effective must be ${wantVerdict}, got ${effective}`);
  assert(rule && rule.provider === "openrouter" && rule.corpus === corpus,
    `${msg} — must resolve via an EXPLICIT ${corpus} x openrouter rule, got ${rule ? `${rule.corpus} x ${rule.provider}` : "default"}`);
  if (wantHard === true) assert(rule.hard === true, `${msg} — the explicit rule must be hard`);
  if (wantHard === false) assert(rule.hard === undefined,
    `${msg} — the explicit rule must be NON-hard (operator-configurable, 2026-08-15 ruling), got hard=${rule.hard}`);
}
assertOpenRouterCell("himmel-code", "inference", "allow", null,
  "himmel-code x openrouter x inference — the lane's authorizing cell");
assertOpenRouterCell("handover-state", "inference", "allow", null,
  "handover-state x openrouter x inference — substrate-shaped session lane");
assertOpenRouterCell("salus", "extraction", "deny", false,
  "salus x openrouter — PHI denied by default, cell operator-configurable (2026-08-15 ruling)");
assertOpenRouterCell("voice-audio", "stt", "deny", false,
  "voice-audio x openrouter — audio denied by default, cell operator-configurable (2026-08-15 ruling)");
assertOpenRouterCell("luna-personal", "inference", "deny", false,
  "luna-personal x openrouter — vault DENY per ruling");
assertOpenRouterCell("luna-clippings", "extraction", "deny", false,
  "luna-clippings x openrouter — vault DENY per ruling");
assert(evaluate("luna-personal", "openrouter", "enrichment").effective === "deny",
  "luna-personal x openrouter x enrichment must deny");
assert(evaluate("handover-state", "openrouter", "embedding").effective === "deny",
  "handover-state x openrouter x embedding must deny (no bulk pipelines over the transit vendor)");

for (const corpus of ["himmel-code", "handover-state"]) {
  const { effective, rule } = evaluate(corpus, "deepseek", "inference");
  assert(effective === "conditional", `${corpus} DeepSeek inference needs station opt-in`);
  assert(rule && rule.corpus === corpus && rule.provider === "deepseek" &&
    rule.purpose === "inference" && rule.condition === "HIMMEL_DEEPSEEK_INFERENCE_OK=1",
    `${corpus} DeepSeek inference must use its explicit station condition`);
}
for (const corpus of ["luna-personal", "luna-clippings", "salus", "voice-audio"]) {
  assert(evaluate(corpus, "deepseek", "inference").effective === "deny",
    `${corpus} DeepSeek inference stays denied`);
}

for (const p of ["firecrawl", "jina-reader"]) {
  assert(providers.includes(p), `provider ${p} must be declared`);
  const { effective, rule } = evaluate("luna-clippings", p, "enrichment");
  assert(effective === "allow" && rule?.verdict === "allow+log" &&
    rule.corpus === "luna-clippings" && rule.provider === p && rule.purpose === "enrichment",
    `luna-clippings x ${p} x enrichment must be allow+log via its OWN row, got ${effective}/${rule?.verdict}`);
  for (const u of purposes.filter(x => x !== "enrichment")) {
    assert(evaluate("luna-clippings", p, u).effective === "deny", `luna-clippings x ${p} x ${u} must deny`);
  }
  for (const c of ["luna-personal", "handover-state", "salus", "voice-audio"]) {
    for (const u of purposes) {
      assert(evaluate(c, p, u).effective === "deny", `${c} x ${p} x ${u} must deny`);
    }
  }
}

assert(providers.includes("builder-io"), "builder-io provider must be declared");
for (const u of purposes) {
  const { effective, rule } = evaluate("salus", "builder-io", u);
  assert(effective === "deny" && rule && rule.corpus === "salus" &&
         rule.provider === "builder-io" && rule.hard === true,
    `salus x builder-io x ${u} must deny via its OWN hard builder-io row`);
}

assert(providers.includes("ollama-cloud"), "ollama-cloud provider must be declared");
for (const c of ["himmel-code", "luna-personal", "luna-clippings", "handover-state"]) {
  assert(evaluate(c, "ollama-cloud", "extraction").effective === "allow",
    `${c} x ollama-cloud x extraction must be allow`);
}
for (const c of ["luna-personal", "luna-clippings", "handover-state"]) {
  for (const u of purposes.filter(x => x !== "extraction")) {
    assert(evaluate(c, "ollama-cloud", u).effective === "deny",
      `${c} x ollama-cloud x ${u} must deny (the ollama-cloud allow is extraction-only)`);
  }
}

assert(evaluate("mcp-tool-catalog", "atlassian-mcp", "catalog-fetch").effective === "allow",
  "mcp-tool-catalog x atlassian-mcp x catalog-fetch must be allow");
for (const u of purposes.filter(x => x !== "catalog-fetch")) {
  assert(evaluate("mcp-tool-catalog", "atlassian-mcp", u).effective === "deny",
    `mcp-tool-catalog x atlassian-mcp x ${u} must stay deny — only tools/list is permitted`);
}
for (const c of corpora.filter(x => x !== "mcp-tool-catalog")) {
  for (const u of purposes) {
    assert(evaluate(c, "atlassian-mcp", u).effective === "deny",
      `${c} x atlassian-mcp x ${u} must be deny — the allow is scoped to the tool catalog`);
  }
}
for (const p of providers.filter(x => x !== "atlassian-mcp")) {
  assert(evaluate("mcp-tool-catalog", p, "catalog-fetch").effective === "deny",
    `mcp-tool-catalog x ${p} x catalog-fetch must be deny — the allow is scoped to atlassian-mcp`);
}

for (const u of purposes) {
  const { effective, rule } = evaluate("salus", "deepseek", u);
  assert(effective === "deny" && rule && rule.corpus === "salus" && rule.provider === "deepseek" &&
         rule.purpose === "*" && rule.hard === true,
    `salus x deepseek x ${u} must deny via its OWN hard deepseek row`);
}
{
  const { effective, rule } = evaluate("luna-clippings", "deepseek", "enrichment");
  assert(effective === "conditional" && rule && rule.corpus === "luna-clippings" && rule.provider === "deepseek" &&
         rule.purpose === "enrichment" && rule.condition === "FOLLOW_WEB_DEEPSEEK=1" && rule.hard === undefined,
    `luna-clippings x deepseek x enrichment must be conditional on FOLLOW_WEB_DEEPSEEK=1 via its OWN row, got ${effective}`);
}
for (const u of purposes.filter(x => x !== "enrichment"))
  assert(evaluate("luna-clippings", "deepseek", u).effective === "deny", `luna-clippings x deepseek x ${u} must stay deny (the carve-out opens enrichment only)`);
for (const c of ["luna-personal", "handover-state", "voice-audio", "jira-mirror", "operator-repos"])
  assert(evaluate(c, "deepseek", "enrichment").effective === "deny", `${c} x deepseek x enrichment must stay deny (the carve-out opens luna-clippings only)`);

assert(providers.includes("peer-telegram"), "provider peer-telegram must be declared");
assert(purposes.includes("peer-message"), "purpose peer-message must be declared");
assert(corpora.includes("peer-desk"), "corpus peer-desk must be declared");
{
  const evalMod = await import(join(dirname(fileURLToPath(import.meta.url)), "egress-matrix-eval.mjs"));
  const got = evalMod.evaluate(evalMod.loadMatrix(), "peer-desk", "peer-telegram", "peer-message");
  assert(got.verdict === "allow", `imported evaluate(peer-desk, peer-telegram, peer-message) must be allow, got ${got.verdict}`);
  const cli = spawnSync(process.execPath,
    [join(dirname(fileURLToPath(import.meta.url)), "egress-matrix-eval.mjs"), "peer-desk", "peer-telegram", "peer-message"],
    { encoding: "utf8" });
  assert(cli.status === 0 && cli.stdout.split("\t")[0] === "allow",
    `CLI first field for peer-desk x peer-telegram x peer-message must be allow, got status ${cli.status} ${JSON.stringify(cli.stdout)}`);
}
for (const c of ["salus", "luna-personal", "handover-state", "jira-mirror"])
  assert(evaluate(c, "peer-telegram", "peer-message").effective === "deny", `${c} x peer-telegram x peer-message must deny`);

assert(corpora.includes("peer-jobs"), "corpus peer-jobs must be declared");
assert(evaluate("peer-jobs", "peer-telegram", "peer-message").effective === "allow", "peer-jobs x peer-telegram x peer-message must allow");
for (const u of purposes.filter(x => x !== "peer-message"))
  assert(evaluate("peer-jobs", "peer-telegram", u).effective === "deny", `peer-jobs x peer-telegram x ${u} must deny`);
assert(evaluate("peer-jobs", "peer-telegram", "peer-message").rule?.corpus === "peer-jobs", "peer-jobs x peer-telegram x peer-message must come from its own row");

assert(corpora.includes("operator-reply"), "corpus operator-reply must be declared");
assert(evaluate("operator-reply", "peer-telegram", "peer-message").effective === "allow", "operator-reply x peer-telegram x peer-message must allow");
for (const u of purposes.filter(x => x !== "peer-message"))
  assert(evaluate("operator-reply", "peer-telegram", u).effective === "deny", `operator-reply x peer-telegram x ${u} must deny`);
{
  const own = m.rules.filter(r => r.corpus === "operator-reply");
  assert(own.length === 1 && own[0].provider === "peer-telegram" && own[0].purpose === "peer-message" && own[0].verdict === "allow",
    `operator-reply must have exactly one row of its own, peer-telegram x peer-message allow, got ${JSON.stringify(own.map(r => [r.provider, r.purpose, r.verdict]))}`);
}
assert(evaluate("operator-reply", "peer-telegram", "peer-message").rule?.corpus === "operator-reply", "operator-reply x peer-telegram x peer-message must come from its own row");

assert(corpora.includes("chief-tell"), "corpus chief-tell must be declared");
assert(evaluate("chief-tell", "peer-telegram", "peer-message").effective === "allow", "chief-tell x peer-telegram x peer-message must allow");
assert(evaluate("chief-tell", "peer-telegram", "peer-message").rule?.corpus === "chief-tell", "chief-tell x peer-telegram x peer-message must come from its own row");
assert(evaluate("chief-tell", "ollama-cloud", "extraction").effective === "deny", "chief-tell x ollama-cloud x extraction must deny");
for (const u of purposes.filter(x => x !== "peer-message"))
  assert(evaluate("chief-tell", "peer-telegram", u).effective === "deny", `chief-tell x peer-telegram x ${u} must deny`);
for (const p of providers) for (const u of purposes) {
  if (p === "peer-telegram" && u === "peer-message") continue;
  assert(evaluate("chief-tell", p, u).effective === "deny", `chief-tell x ${p} x ${u} must deny`);
}
{
  const own = m.rules.filter(r => r.corpus === "chief-tell");
  assert(own.length === 2, `chief-tell must have exactly two rows of its own, got ${own.length}`);
}
assert(corpora.includes("peer-pairing"), "corpus peer-pairing must be declared");
assert(evaluate("peer-pairing", "peer-telegram", "peer-message").effective === "allow", "peer-pairing x peer-telegram x peer-message must allow");
assert(evaluate("peer-pairing", "peer-telegram", "peer-message").rule?.corpus === "peer-pairing", "peer-pairing x peer-telegram x peer-message must come from its own row");
assert(evaluate("peer-pairing", "ollama-cloud", "extraction").effective === "deny", "peer-pairing x ollama-cloud x extraction must deny");
for (const p of providers) for (const u of purposes) {
  if (p === "peer-telegram" && u === "peer-message") continue;
  assert(evaluate("peer-pairing", p, u).effective === "deny", `peer-pairing x ${p} x ${u} must deny`);
}
{
  const own = m.rules.filter(r => r.corpus === "peer-pairing");
  assert(own.length === 2, `peer-pairing must have exactly two rows of its own, got ${own.length}`);
  const open = m.rules.findIndex(r => r.corpus === "*" && r.provider === "ollama-cloud" && r.purpose === "extraction");
  assert(own.every(r => m.rules.indexOf(r) < open), "both peer-pairing rows must come before the * x ollama-cloud x extraction row");
}

assert(!corpora.includes("unknown-source") && !m.rules.some(r => r.corpus === "unknown-source"), "unknown-source must name no corpus and no row");
assert(evaluate("unknown-source", "peer-telegram", "peer-message").effective === "deny", "unknown-source x peer-telegram x peer-message must deny");

assert(corpora.includes("adopter-repo"), "corpus adopter-repo must be declared");
{
  const { effective, rule } = evaluate("adopter-repo", "anthropic", "extraction");
  assert(effective === "conditional" && rule && rule.corpus === "adopter-repo" && rule.provider === "anthropic" && /listed/.test(rule.condition || ""),
    `adopter-repo x anthropic x extraction must be conditional on a listed root via its OWN row, got ${effective}`);
  for (const p of providers) for (const u of purposes) {
    if (p === "anthropic" && u === "extraction") continue;
    assert(evaluate("adopter-repo", p, u).effective === "deny", `adopter-repo x ${p} x ${u} must deny`);
  }
}

assert(providers.includes("google-antigravity"), "google-antigravity provider must be declared");
{
  const agyAllowed = ["himmel-code", "handover-state", "luna-personal", "luna-clippings", "salus"];
  for (const c of agyAllowed) {
    const { effective, rule } = evaluate(c, "google-antigravity", "inference");
    const wantPurpose = c === "salus" ? "inference" : "*";
    assert(effective === "allow" && rule && rule.corpus === c && rule.provider === "google-antigravity" &&
      rule.purpose === wantPurpose && rule.hard === undefined,
      `${c} x google-antigravity x inference must be allow via its OWN row, got ${effective}`);
    for (const u of purposes.filter(x => x !== "inference")) {
      const res = evaluate(c, "google-antigravity", u);
      assert(res.effective === (c === "salus" ? "deny" : "allow"),
        `${c} x google-antigravity x ${u} must ${c === "salus" ? "deny (salus is inference-only)" : "allow (parity with anthropic)"}`);
      if (c === "salus") {
        assert(res.rule && res.rule.hard === true, `salus x google-antigravity x ${u} must be HARD deny`);
      }
    }
  }
  for (const u of purposes) {
    const res = evaluate("voice-audio", "google-antigravity", u);
    if (isGranted("voice-audio", "google-antigravity", u)) {
      assert(res.effective === "conditional" && res.rule?.grant === "egress.google_private_corpora_ok" && res.rule.hard === undefined,
        `voice-audio x google-antigravity x ${u} must be conditional via its OWN granted row`);
    } else {
      assert(res.effective === "deny" && res.rule && res.rule.hard === true,
        `voice-audio x google-antigravity x ${u} must be HARD deny`);
    }
  }
  for (const c of corpora.filter(x => !agyAllowed.includes(x))) {
    for (const u of purposes) {
      const res = evaluate(c, "google-antigravity", u);
      if (isGranted(c, "google-antigravity", u)) {
        assert(res.effective === "conditional" && res.rule?.grant === "egress.google_private_corpora_ok" && res.rule.hard === undefined,
          `${c} x google-antigravity x ${u} must be conditional via its OWN granted row`);
      } else {
        assert(res.effective === "deny",
          `${c} x google-antigravity x ${u} must deny`);
      }
    }
  }
}

{
  const salusHarnesses = {
    gemini: "google-antigravity", cursor: "cursor", x: "grok-harness",
    copilot: "copilot-cli", anthropic: "anthropic", openai: "openai-codex",
  };
  const salusSix = Object.values(salusHarnesses);
  for (const p of salusSix) {
    assert(providers.includes(p), `provider ${p} must be declared`);
    const { effective, rule } = evaluate("salus", p, "inference");
    assert(effective === "allow" && rule && rule.corpus === "salus" && rule.provider === p &&
      rule.purpose === "inference" && rule.verdict === "allow" && rule.hard === undefined &&
      typeof rule.why === "string" && rule.why.length > 0,
      `salus x ${p} x inference must be a non-hard allow via its OWN row with a why, got ${effective}/${rule ? `${rule.corpus} x ${rule.provider} x ${rule.purpose}` : "default"}`);
    for (const u of purposes.filter(x => x !== "inference")) {
      const res = evaluate("salus", p, u);
      assert(res.effective === "deny" && res.rule && res.rule.hard === true,
        `salus x ${p} x ${u} must stay HARD deny (inference only)`);
    }
  }
  const salusAllowProviders = m.rules.filter(r => r.corpus === "salus" && (r.verdict === "allow" || r.verdict === "allow+log"))
    .map(r => `${r.provider} x ${r.purpose} = ${r.verdict}`).sort();
  const salusAllowWanted = [...salusSix.map(p => `${p} x inference = allow`), "xai-grokbot x luna-mcp-read = allow+log"].sort();
  assert(JSON.stringify(salusAllowProviders) === JSON.stringify(salusAllowWanted),
    `salus allow rows must be exactly the six inference harnesses plus the xai-grokbot luna-mcp-read cell, got ${JSON.stringify(salusAllowProviders)}`);
  for (const p of providers.filter(x => !salusSix.includes(x) && x !== "local-ollama" && x !== "ollama-cloud").concat(["brand-new-provider", "xai", "grok", "github-copilot"])) {
    for (const u of purposes) {
      const res = evaluate("salus", p, u);
      if (isGranted("salus", p, u)) {
        assert(res.effective === "conditional" && res.rule?.grant === "egress.google_private_corpora_ok" && res.rule.hard === undefined,
          `salus x ${p} x ${u} must be conditional via its OWN granted row`);
      } else if (isSalusRead(p, u)) {
        assert(res.effective === "allow" && res.rule?.verdict === "allow+log", `salus x ${p} x ${u} must be allow+log (decision 2209)`);
      } else {
        assert(res.effective === "deny", `salus x ${p} x ${u} must deny (not one of the six ruled harnesses)`);
      }
    }
  }
  assert(evaluate("salus", "brand-new-provider", "inference").rule?.hard === true,
    "an unlisted provider must be refused by the HARD salus wildcard");
  for (const p of ["google-gemini", "xai-grokbot", "openai-chatgpt"]) {
    assert(evaluate("salus", p, "inference").effective === "deny" && evaluate("salus", p, "inference").rule?.hard === true,
      `salus x ${p} x inference must stay HARD deny`);
  }
  for (const u of ["embedding", "rerank", "query-expansion"]) {
    const { effective, rule } = evaluate("salus", "openrouter", u);
    assert(effective === "deny" && rule && rule.provider === "openrouter" && rule.purpose === u && rule.hard === true,
      `salus x openrouter x ${u} must stay its OWN HARD deny row`);
  }
  const wildIdx = m.rules.findIndex(r => r.corpus === "salus" && r.provider === "*" && r.purpose === "*");
  for (const p of ["cursor", "grok-harness", "copilot-cli", "anthropic"]) {
    const idx = m.rules.findIndex(r => r.corpus === "salus" && r.provider === p && r.purpose === "inference");
    assert(idx >= 0 && idx < wildIdx, `the salus x ${p} allow row must precede the salus hard wildcard`);
  }
  const readIdx = m.rules.findIndex(r => r.corpus === "salus" && r.provider === "xai-grokbot");
  assert(readIdx >= 0 && readIdx === wildIdx - 1, `the salus x xai-grokbot read row must sit directly above the salus hard wildcard (got ${readIdx}, ${wildIdx})`);
  assert(m.rules.filter(r => r.corpus === "salus" && r.provider === "xai-grokbot").length === 1, "salus must have exactly one xai-grokbot row");
  assert(!m.rules.some(r => r.corpus === "salus" && r.provider === "openai-chatgpt"), "salus must have no openai-chatgpt row");
  for (const p of ["xai-grokbot", "openai-chatgpt"]) {
    for (const u of purposes.concat(["luna-mcp-write"]).filter(x => !isSalusRead(p, x))) {
      const res = evaluate("salus", p, u);
      assert(res.effective === "deny" && res.rule?.provider === "*" && res.rule.hard === true,
        `salus x ${p} x ${u} must stay HARD deny via the salus wildcard, got ${res.effective}`);
    }
  }
  for (const p of ["cursor", "grok-harness", "copilot-cli"])
    assert(typeof m.providers[p]?.region === "string" && m.providers[p].region.length > 0, `provider ${p} must declare a region`);
}

const mcpReadProviders = ["openai-chatgpt", "xai-grokbot"];
const mcpReadCorpora = ["luna-clippings", "luna-personal", "himmel-code", "operator-repos", "jira-mirror", "roadmap-plan", "skill-index"];
for (const p of mcpReadProviders) assert(providers.includes(p), `provider ${p} must be declared`);
assert(purposes.includes("luna-mcp-read"), "purpose luna-mcp-read must be declared");
assert(purposes.includes("luna-mcp-write"), "purpose luna-mcp-write must be declared");
const mcpWriteCorpora = ["luna-clippings", "luna-personal"];
const isMcpWrite = (c, p, u) => mcpWriteCorpora.includes(c) && p === "xai-grokbot" && u === "luna-mcp-write";
{
  const writeRules = m.rules.filter(r => r.purpose === "luna-mcp-write");
  assert(writeRules.length === 2, `exactly 2 rules may name luna-mcp-write, got ${writeRules.length}`);
  for (const c of mcpWriteCorpora) {
    const { effective, rule } = evaluate(c, "xai-grokbot", "luna-mcp-write");
    assert(effective === "allow" && rule && rule.verdict === "allow+log" && rule.corpus === c && rule.provider === "xai-grokbot" &&
      rule.purpose === "luna-mcp-write" && rule.hard === undefined && typeof rule.why === "string" && rule.why.length > 0,
      `${c} x xai-grokbot x luna-mcp-write must be allow+log via its OWN non-hard row, got ${effective}`);
  }
  for (const c of corpora) {
    for (const p of ["openai-chatgpt", "xai-grokbot"].filter(x => !isMcpWrite(c, x, "luna-mcp-write"))) {
      assert(evaluate(c, p, "luna-mcp-write").effective === "deny", `${c} x ${p} x luna-mcp-write must deny`);
    }
  }
}
{
  const readRules = m.rules.filter(r => r.purpose === "luna-mcp-read");
  assert(readRules.length === 16, `exactly 16 rules may name luna-mcp-read, got ${readRules.length}`);
  for (const r of readRules.filter(x => x.corpus !== "gmail" && x.corpus !== "salus"))
    assert(mcpReadProviders.includes(r.provider) && mcpReadCorpora.includes(r.corpus) && r.verdict === "allow+log" && r.hard === undefined,
      `luna-mcp-read rule ${r.corpus} x ${r.provider} must be a non-hard allow+log over a listed corpus and provider`);
  for (const p of mcpReadProviders) {
    for (const c of mcpReadCorpora) {
      const { effective, rule } = evaluate(c, p, "luna-mcp-read");
      assert(effective === "allow" && rule && rule.verdict === "allow+log" && rule.corpus === c && rule.provider === p &&
        rule.purpose === "luna-mcp-read" && rule.hard === undefined,
        `${c} x ${p} x luna-mcp-read must be allow+log via its OWN literal row, got ${effective}/${rule ? `${rule.corpus} x ${rule.provider} x ${rule.purpose}` : "default"}`);
      assert(typeof rule?.why === "string" && rule.why.length > 0, `${c} x ${p} x luna-mcp-read row must carry a why`);
    }
    for (const c of mcpReadCorpora) {
      for (const u of purposes.filter(x => x !== "luna-mcp-read" && !isMcpWrite(c, p, x))) {
        const { effective, rule } = evaluate(c, p, u);
        assert(effective === "deny", `${c} x ${p} x ${u} must deny (luna-mcp-read is the only open purpose outside the two write rows), got ${effective}`);
        if (c === "himmel-code")
          assert(rule && rule.verdict === "deny" && rule.corpus === "himmel-code" && rule.provider === p && rule.purpose === "*",
            `himmel-code x ${p} x ${u} must deny via the EXPLICIT himmel-code x ${p} x * deny row, not the himmel-code wildcard allow, got ${rule ? `${rule.corpus} x ${rule.provider} x ${rule.purpose} = ${rule.verdict}` : "default"}`);
      }
    }
    for (const c of corpora.filter(x => !mcpReadCorpora.includes(x) && x !== "gmail")) {
      for (const u of purposes.filter(x => !(c === "salus" && isSalusRead(p, x)))) {
        assert(evaluate(c, p, u).effective === "deny", `${c} x ${p} x ${u} must deny (not a qmd read corpus)`);
      }
    }
    for (const c of ["salus", "voice-audio"]) {
      for (const u of purposes.filter(x => !(c === "salus" && isSalusRead(p, x)))) {
        const { effective, rule } = evaluate(c, p, u);
        assert(effective === "deny" && rule && rule.corpus === c && rule.provider === "*" && rule.purpose === "*" && rule.hard === true,
          `${c} x ${p} x ${u} must deny via the HARD ${c} wildcard, got ${effective}`);
      }
    }
    const readIdx = m.rules.findIndex(r => r.corpus === "himmel-code" && r.provider === p && r.purpose === "luna-mcp-read");
    const denyIdx = m.rules.findIndex(r => r.corpus === "himmel-code" && r.provider === p && r.purpose === "*");
    const wildIdx = m.rules.findIndex(r => r.corpus === "himmel-code" && r.provider === "*" && r.purpose === "*");
    assert(readIdx >= 0 && denyIdx > readIdx && wildIdx > denyIdx,
      `himmel-code x ${p}: the luna-mcp-read allow must precede the provider-wide deny, which must precede the himmel-code wildcard allow (got ${readIdx}, ${denyIdx}, ${wildIdx})`);
    const salusIdx = m.rules.findIndex(r => r.corpus === "salus" && r.provider === "*" && r.purpose === "*" && r.hard === true);
    assert(salusIdx >= 0 && salusIdx < readIdx, `the salus hard wildcard must precede every non-salus ${p} luna-mcp-read row`);
  }
  assert(evaluate("himmel-code", "brand-new-provider", "inference").effective === "allow",
    "the himmel-code wildcard allow must stay open for providers that have no deny row of their own");
  const lunaPersonalWhy = m.corpora["luna-personal"];
  assert(/handovers\//.test(lunaPersonalWhy) && /sessions\//.test(lunaPersonalWhy) && /chats\//.test(lunaPersonalWhy) && /repo: salus/.test(lunaPersonalWhy),
    "the luna-personal corpus text must say nested handovers/, sessions/, chats/ and repo: salus notes classify as luna-personal");
  for (const c of mcpReadCorpora.filter(x => x !== "himmel-code")) {
    const codexRead = evaluate(c, "openai-codex", "luna-mcp-read");
    assert(codexRead.effective === evaluate(c, "anthropic", "luna-mcp-read").effective &&
      (codexRead.effective === "deny" || codexRead.rule?.provider === "openai-codex"),
      `${c} x openai-codex x luna-mcp-read must match anthropic and open only through a codex row, never a chatgpt row`);
  }
  assert(evaluate("himmel-code", "openai-codex", "luna-mcp-read").rule?.provider === "*",
    "himmel-code x openai-codex x luna-mcp-read may resolve only through the himmel-code wildcard, never a chatgpt row");
  for (const c of ["luna-personal", "luna-clippings"]) {
    assert(evaluate(c, "openai-codex", "inference").effective === "allow" && evaluate(c, "openai-chatgpt", "inference").effective === "deny",
      `${c}: openai-codex inference must stay allow while openai-chatgpt inference stays deny`);
  }
  assert(m.rules.filter(r => r.provider === "openai-codex").every(r => r.purpose !== "luna-mcp-read"),
    "no openai-codex row may name luna-mcp-read");
}

assert(corpora.includes("gmail"), "corpus gmail must be declared");
assert(m.rules.filter(r => r.corpus === "gmail").length === 2 + GRANTED.filter(([c]) => c === "gmail").length,
  "gmail must have the grokbot read row, its four granted inference rows, and the wildcard deny");
for (const p of providers) {
  for (const u of purposes) {
    const open = p === "xai-grokbot" && u === "luna-mcp-read";
    const { effective, rule } = evaluate("gmail", p, u);
    if (isGranted("gmail", p, u)) {
      assert(effective === "conditional" && rule && rule.corpus === "gmail" && rule.provider === p &&
        rule.purpose === u && rule.grant === "egress.google_private_corpora_ok" && rule.hard === undefined,
        `gmail x ${p} x ${u} must be conditional via its OWN granted row, got ${effective}`);
    } else {
      assert(effective === (open ? "allow" : "deny"), `gmail x ${p} x ${u} must ${open ? "allow" : "deny"}, got ${effective}`);
      if (open) assert(rule && rule.corpus === "gmail" && rule.provider === p && rule.purpose === u && rule.hard === undefined,
        `gmail x ${p} x ${u} must be open via its OWN literal row`);
    }
  }
}
{
  assert(evaluate("gmail", "xai-grokbot", "luna-mcp-read").rule?.verdict === "allow+log", "gmail x xai-grokbot x luna-mcp-read must be allow+log (a ledger line per call)");
  assert(evaluate("gmail", "anthropic", "inference").effective === "deny", "gmail x anthropic x inference must deny: only xai-grokbot reads the mail");
  assert(evaluate("gmail", "openai-chatgpt", "luna-mcp-read").effective === "deny", "gmail x openai-chatgpt x luna-mcp-read must deny: only xai-grokbot reads the mail");
  const wild = m.rules.findIndex(r => r.corpus === "gmail" && r.provider === "*" && r.purpose === "*");
  const firstStar = m.rules.findIndex(r => r.corpus === "*" && r.provider !== "google-gemini");
  assert(wild >= 0 && m.rules[wild].verdict === "deny", "the gmail wildcard row must be a deny");
  assert(firstStar > wild, "the gmail wildcard deny must precede every wildcard-corpus row except the hard gemini deny");
}

{
  const t3Five = ["google-antigravity", "openai-codex", "copilot-cli", "cursor", "grok-harness"];
  const parityOpen = new Set(["adopter-repo x extraction"]);
  for (const p of t3Five) {
    assert(providers.includes(p), `provider ${p} must be declared`);
    for (const c of corpora) {
      for (const u of purposes) {
        if (parityOpen.has(`${c} x ${u}`)) continue;
        const want = evaluate(c, "anthropic", u);
        const got = evaluate(c, p, u);
        if (isGranted(c, p, u)) {
          assert(got.effective === "conditional" && got.rule?.grant === "egress.google_private_corpora_ok" && got.rule.hard === undefined,
            `${c} x ${p} x ${u} must be conditional via its OWN granted row, got ${got.effective}`);
        } else {
          assert(got.effective === want.effective && (got.rule?.hard === true) === (want.rule?.hard === true),
            `${c} x ${p} x ${u} must match anthropic (${want.effective}${want.rule?.hard ? " hard" : ""}), got ${got.effective}${got.rule?.hard ? " hard" : ""}`);
        }
      }
    }
  }
  assert(evaluate("adopter-repo", "anthropic", "extraction").effective === "conditional" &&
    t3Five.every(p => evaluate("adopter-repo", p, "extraction").effective === "deny"),
    "adopter-repo x extraction stays out of the parity row: anthropic conditional, the five deny (deferred reviewer-confirm cell)");
  for (const p of [...t3Five, "anthropic"]) {
    for (const u of purposes.filter(x => x !== "inference")) {
      const res = evaluate("salus", p, u);
      assert(res.effective === "deny" && res.rule?.hard === true, `salus x ${p} x ${u} must stay HARD deny`);
    }
    for (const u of purposes) {
      const res = evaluate("voice-audio", p, u);
      if (isGranted("voice-audio", p, u)) {
        assert(res.effective === "conditional" && res.rule?.grant === "egress.google_private_corpora_ok" && res.rule.hard === undefined,
          `voice-audio x ${p} x ${u} must be conditional via its OWN granted row`);
      } else {
        assert(res.effective === "deny" && res.rule?.hard === true, `voice-audio x ${p} x ${u} must stay HARD deny`);
      }
      const gm = evaluate("gmail", p, u);
      if (isGranted("gmail", p, u)) {
        assert(gm.effective === "conditional" && gm.rule?.grant === "egress.google_private_corpora_ok" && gm.rule.hard === undefined,
          `gmail x ${p} x ${u} must be conditional via its OWN granted row`);
      } else {
        assert(gm.effective === "deny", `gmail x ${p} x ${u} must stay deny (open question, out of scope)`);
      }
    }
  }
  for (const c of corpora) for (const u of purposes) {
    const res = evaluate(c, "google-gemini", u);
    assert(res.effective === "deny" && res.rule?.hard === true, `${c} x google-gemini x ${u} must stay HARD deny`);
  }
  for (const p of ["openai-chatgpt", "xai-grokbot"]) {
    for (const c of ["handover-state", "luna-personal", "luna-clippings"]) {
      assert(evaluate(c, p, "inference").effective === "deny", `${c} x ${p} x inference must stay deny (external assistants, not T3 workers)`);
    }
  }
}

{
  const grantedRows = m.rules.filter(r => Object.prototype.hasOwnProperty.call(r, "grant"));
  assert(grantedRows.length === GRANTED.length,
    `I1: expected ${GRANTED.length} rows with grant, got ${grantedRows.length}`);
  for (const r of grantedRows) {
    assert(r.corpus !== "*" && r.provider !== "*" && r.purpose !== "*",
      `I1: granted row ${r.corpus} x ${r.provider} x ${r.purpose} must not use '*' wildcard`);
    assert(r.verdict === "conditional" && r.grant === "egress.google_private_corpora_ok" &&
      r.hard === undefined && typeof r.condition === "string" && r.condition.length > 0 &&
      typeof r.why === "string" && r.why.length > 0,
      `I1: granted row ${r.corpus} x ${r.provider} x ${r.purpose} must be non-hard conditional with grant egress.google_private_corpora_ok`);
  }
  const actualGranted = grantedRows.map(r => `${r.corpus} x ${r.provider} x ${r.purpose}`).sort();
  const wantGranted = [...GRANTED_SET].sort();
  assert(JSON.stringify(actualGranted) === JSON.stringify(wantGranted),
    `I1: granted rows must equal GRANTED, got ${JSON.stringify(actualGranted)}`);
  for (const [c, p, u] of GRANTED) {
    const { effective, rule } = evaluate(c, p, u);
    const ruleIdx = m.rules.findIndex(r => r.corpus === c && r.provider === p && r.purpose === u && r.grant === "egress.google_private_corpora_ok");
    const wildIdx = m.rules.findIndex(r => r.corpus === c && r.provider === "*" && r.purpose === "*");
    assert(effective === "conditional" && rule && rule.grant === "egress.google_private_corpora_ok" &&
      ruleIdx >= 0 && wildIdx > ruleIdx,
      `I1: ${c} x ${p} x ${u} must match its own granted row ahead of the ${c} wildcard`);
  }

  for (const wc of ["salus", "voice-audio", "gmail"]) {
    const w = m.rules.find(r => r.corpus === wc && r.provider === "*" && r.purpose === "*");
    const why = w?.why || "";
    assert(why.includes("1866"), `text: ${wc} wildcard why must cite 1866`);
    assert(!why.includes("no operator decision can be recorded here"),
      `text: ${wc} wildcard why must drop old no-operator-decision closing sentence`);
    assert(!why.includes("mail stays on local models") &&
      !why.includes("Not hard: a future operator decision may widen it by editing one cell"),
      `text: ${wc} wildcard why must drop old closing sentence`);
  }
  for (const gp of ["google-gemini-api", "google-gemini-batch", "google-colab", "google-antigravity"]) {
    assert((m.providers[gp]?.note || "").includes("1866"), `text: provider ${gp} note must cite 1866`);
  }
  assert(JSON.stringify(m.semantics?.verdicts || {}).includes("grant"),
    "text: semantics.verdicts must mention grant");

  const hereDir = dirname(fileURLToPath(import.meta.url));
  const repoRoot = join(hereDir, "..", "..");
  const evalPath = join(hereDir, "egress-matrix-eval.mjs");
  const fencePath = join(hereDir, "graphify-fence.sh");
  const ws = mkdtempSync(join(tmpdir(), "egress-s1-"));
  const modeRestore = [];
  try {
    const writeCfg = (tag, text) => {
      const h = join(ws, tag);
      mkdirSync(join(h, ".himmel"), { recursive: true });
      writeFileSync(join(h, ".himmel", "config.json"), text);
      return h;
    };
    const goodHome = writeCfg("good", JSON.stringify({ egress: { google_private_corpora_ok: true } }));
    const noFileHome = join(ws, "nofile");
    mkdirSync(join(noFileHome, ".himmel"), { recursive: true });
    const noDirHome = join(ws, "nodir");
    mkdirSync(noDirHome, { recursive: true });

    for (const [c, p, u] of GRANTED) {
      const got = ev.evaluateOnStation?.(m, c, p, u, goodHome);
      assert(got?.verdict === "allow+log",
        `good home: ${c} x ${p} x ${u} must return allow+log, got ${got?.verdict}`);
    }

    const realTargetCfg = join(ws, "real-target-cfg.json");
    writeFileSync(realTargetCfg, JSON.stringify({ egress: { google_private_corpora_ok: true } }));
    const linkedCfgHome = join(ws, "linked-cfg");
    mkdirSync(join(linkedCfgHome, ".himmel"), { recursive: true });
    symlinkSync(realTargetCfg, join(linkedCfgHome, ".himmel", "config.json"));

    const realDotHimmel = join(ws, "real-dot-himmel");
    mkdirSync(realDotHimmel, { recursive: true });
    writeFileSync(join(realDotHimmel, "config.json"), JSON.stringify({ egress: { google_private_corpora_ok: true } }));
    const linkedDirHome = join(ws, "linked-dir");
    mkdirSync(linkedDirHome, { recursive: true });
    symlinkSync(realDotHimmel, join(linkedDirHome, ".himmel"));

    const dirCfgHome = join(ws, "dir-cfg");
    mkdirSync(join(dirCfgHome, ".himmel", "config.json"), { recursive: true });

    const mode000Home = writeCfg("mode-000", JSON.stringify({ egress: { google_private_corpora_ok: true } }));
    const mode000Cfg = join(mode000Home, ".himmel", "config.json");
    chmodSync(mode000Cfg, 0o000);
    modeRestore.push(mode000Cfg);
    let canRead000 = false;
    try { readFileSync(mode000Cfg); canRead000 = true; } catch {}

    const badHomes = [
      ["no-dir", noDirHome, true],
      ["no-file", noFileHome, true],
      ["empty-obj", writeCfg("empty-obj", "{}"), true],
      ["egress-true", writeCfg("egress-true", '{"egress":true}'), true],
      ["egress-array", writeCfg("egress-array", '{"egress":[]}'), true],
      ["val-false", writeCfg("val-false", '{"egress":{"google_private_corpora_ok":false}}'), true],
      ["val-str-true", writeCfg("val-str-true", '{"egress":{"google_private_corpora_ok":"true"}}'), true],
      ["val-yes", writeCfg("val-yes", '{"egress":{"google_private_corpora_ok":"yes"}}'), true],
      ["val-one", writeCfg("val-one", '{"egress":{"google_private_corpora_ok":1}}'), true],
      ["val-null", writeCfg("val-null", '{"egress":{"google_private_corpora_ok":null}}'), true],
      ["val-arr-true", writeCfg("val-arr-true", '{"egress":{"google_private_corpora_ok":[true]}}'), true],
      ["top-array", writeCfg("top-array", '[{"egress":{"google_private_corpora_ok":true}}]'), true],
      ["malformed", writeCfg("malformed", '{"egress":{"google_private_corpora_ok":true'), true],
      ["dir-config", dirCfgHome, true],
      ["linked-config", linkedCfgHome, true],
      ["linked-dot-himmel", linkedDirHome, true],
      ["empty-home", "", false],
      ["relative-home", "relative/home", false],
      ["non-string-null", null, false],
      ["non-string-num", 123, false],
      ["non-string-obj", {}, false],
    ];
    if (!canRead000) badHomes.push(["mode-000", mode000Home, true]);

    for (const [label, bh, wantPathNote] of badHomes) {
      for (const [c, p, u] of GRANTED) {
        const got = ev.evaluateOnStation?.(m, c, p, u, bh);
        assert(got?.verdict === "deny",
          `I2 (${label}): ${c} x ${p} x ${u} must deny, got ${got?.verdict}`);
        if (wantPathNote) {
          const expectedCfg = join(bh, ".himmel", "config.json");
          assert(typeof got?.note === "string" && got.note.includes(expectedCfg),
            `I2 (${label}): denial note must name ${expectedCfg}, got ${JSON.stringify(got?.note)}`);
        }
      }
    }

    const preloadPath = join(ws, "stub-userinfo.cjs");
    writeFileSync(preloadPath, [
      'const os = require("node:os");',
      'const { syncBuiltinESMExports } = require("node:module");',
      'const orig = os.userInfo.bind(os);',
      'os.userInfo = (opts) => ({ ...orig(opts), homedir: process.env.STUB_PASSWD_HOME });',
      'syncBuiltinESMExports();',
    ].join("\n"));
    const childCode = `import * as ev from ${JSON.stringify(pathToFileURL(evalPath).href)}; const r = ev.evaluateOnStation?.(ev.loadMatrix(), "salus", "google-gemini-api", "inference"); process.stdout.write(String(r?.verdict));`;
    const plantedDeny = spawnSync(process.execPath, ["--require", preloadPath, "--input-type=module", "-e", childCode], {
      encoding: "utf8",
      env: { ...process.env, STUB_PASSWD_HOME: noFileHome, HOME: goodHome, HIMMEL_CONFIG_DIR: join(goodHome, ".himmel") },
    });
    assert(plantedDeny.status === 0 && plantedDeny.stdout === "deny",
      `default home: planted grant under HOME must deny when passwd home has none, got status=${plantedDeny.status} out=${JSON.stringify(plantedDeny.stdout)}`);
    const stubbedAllow = spawnSync(process.execPath, ["--require", preloadPath, "--input-type=module", "-e", childCode], {
      encoding: "utf8",
      env: { ...process.env, STUB_PASSWD_HOME: goodHome, HOME: noFileHome, HIMMEL_CONFIG_DIR: join(noFileHome, ".himmel") },
    });
    assert(stubbedAllow.status === 0 && stubbedAllow.stdout === "allow+log",
      `default home: grant in stubbed passwd home must return allow+log, got status=${stubbedAllow.status} out=${JSON.stringify(stubbedAllow.stdout)}`);

    assert(ev.stationHome?.({ HOME: "/env/home" }, "http://127.0.0.1:8080", "/pw/home") === "/env/home",
      "stationHome: loopback root returns env.HOME");
    assert(ev.stationHome?.({ HOME: "/env/home" }, "http://127.0.0.1:18080/v1beta", "/pw/home") === "/env/home",
      "stationHome: loopback plain path returns env.HOME");
    for (const nonLoop of [
      "https://generativelanguage.googleapis.com",
      undefined,
      "",
      "http://127.0.0.1.evil.example",
      "http://127.0.0.1@evil.example",
      "http://user@127.0.0.1:8080",
      "http://localhost:8080",
      "http://[::1]:8080",
      "https://127.0.0.1:8080",
      "http://127.0.0.1:8080?x=1",
      "http://127.0.0.1:8080#frag",
      "http://127.0.0.1:0",
      "http://127.0.0.1:70000",
    ]) {
      assert(ev.stationHome?.({ HOME: "/env/home" }, nonLoop, "/pw/home") === "/pw/home",
        `stationHome: ${JSON.stringify(nonLoop)} must return passwdHome`);
    }

    const pSalusNotes = join(ws, "p-salus", "notes");
    mkdirSync(pSalusNotes, { recursive: true });
    writeFileSync(join(ws, "p-salus", ".salus"), "");
    const pLuna = join(ws, "p-luna");
    mkdirSync(join(pLuna, "Clippings"), { recursive: true });
    const pHand = join(ws, "p-hand");
    mkdirSync(pHand, { recursive: true });
    const pHimmel = join(ws, "p-himmel");
    mkdirSync(pHimmel, { recursive: true });
    const pPhi = join(ws, "p-phi");
    mkdirSync(pPhi, { recursive: true });
    const pLedger = join(ws, "p-ledger.jsonl");

    const bothTrueJson = JSON.stringify({
      egress: { google_private_corpora_ok: true },
      graphify: { salus_ollama_cloud_ok: true },
    });
    const pRealCfg = join(ws, "p-real-cfg.json");
    writeFileSync(pRealCfg, bothTrueJson);
    const pLinkedCfg = join(ws, "p-linked-cfg");
    mkdirSync(join(pLinkedCfg, ".himmel"), { recursive: true });
    symlinkSync(pRealCfg, join(pLinkedCfg, ".himmel", "config.json"));

    const pRealDir = join(ws, "p-real-dir");
    mkdirSync(pRealDir, { recursive: true });
    writeFileSync(join(pRealDir, "config.json"), bothTrueJson);
    const pLinkedDir = join(ws, "p-linked-dir");
    mkdirSync(pLinkedDir, { recursive: true });
    symlinkSync(pRealDir, join(pLinkedDir, ".himmel"));

    const pDirCfg = join(ws, "p-dir-cfg");
    mkdirSync(join(pDirCfg, ".himmel", "config.json"), { recursive: true });

    const pMode000 = writeCfg("p-mode-000", bothTrueJson);
    const pMode000Cfg = join(pMode000, ".himmel", "config.json");
    chmodSync(pMode000Cfg, 0o000);
    modeRestore.push(pMode000Cfg);

    const parityRows = [
      ...[true, false, "true", "yes", 1, null, [true]].map((v, idx) => [
        `val-${idx}-${JSON.stringify(v)}`,
        writeCfg(`p-val-${idx}`, JSON.stringify({ egress: { google_private_corpora_ok: v }, graphify: { salus_ollama_cloud_ok: v } })),
        v === true,
      ]),
      ["no-file", noFileHome, false],
      ["dir-config", pDirCfg, false],
      ["linked-config", pLinkedCfg, false],
      ["linked-dot-himmel", pLinkedDir, false],
      ["malformed", writeCfg("p-malformed", '{"egress":{"google_private_corpora_ok":true'), false],
      ["top-array", writeCfg("p-top-array", `[${bothTrueJson}]`), false],
    ];
    if (!canRead000) parityRows.push(["mode-000", pMode000, false]);

    const cleanBaseEnv = { ...process.env };
    for (const k of [
      "GRAPHIFY_SALUS_LOCAL_OK", "GRAPHIFY_CLIPPINGS_GLM_OK", "GRAPHIFY_TOOL_CWD",
      "GRAPHIFY_DECLARED_BACKEND", "OPENAI_BASE_URL", "DEEPSEEK_BASE_URL", "ANTHROPIC_BASE_URL",
      "LUNA_VAULT", "OLLAMA_HOST", "OLLAMA_BASE_URL", "BASH_ENV",
    ]) delete cleanBaseEnv[k];

    for (const [label, ph, wantPermit] of parityRows) {
      rmSync(pLedger, { force: true });
      const fenceRes = spawnSync("bash", [fencePath, "--eval", "salus", "ollama", pSalusNotes, "semantic-update"], {
        encoding: "utf8",
        env: {
          ...cleanBaseEnv,
          HOME: ph,
          OLLAMA_MODEL: "x-cloud",
          GRAPHIFY_LEDGER: pLedger,
          LUNA_VAULT_PATH: pLuna,
          HANDOVER_DIR: pHand,
          CLAUDE_GLM_CONFIG_DIR: pPhi,
          GRAPHIFY_HIMMEL_ROOT: pHimmel,
        },
      });
      const evalRes = ev.evaluateOnStation?.(m, "salus", "google-gemini-api", "inference", ph);
      const fencePermit = fenceRes.status === 0;
      const evalPermit = evalRes?.verdict === "allow+log";
      assert((fenceRes.status === 0 || fenceRes.status === 2) &&
        (evalRes?.verdict === "allow+log" || evalRes?.verdict === "deny") &&
        fencePermit === wantPermit && evalPermit === wantPermit,
        `parity (${label}): fence status=${fenceRes.status} eval=${evalRes?.verdict}, expected permit=${wantPermit}`);
    }

    for (const c of [...corpora, "unknown-corpus"]) {
      for (const p of [...providers, "unknown-provider"]) {
        for (const u of [...purposes, "batch", "eval", "training", "unknown-purpose"]) {
          if (isGranted(c, p, u)) continue;
          const base = ev.evaluate(m, c, p, u);
          const ref = evaluate(c, p, u);
          const gotGood = ev.evaluateOnStation?.(m, c, p, u, goodHome);
          const gotEmpty = ev.evaluateOnStation?.(m, c, p, u, noFileHome);
          const collapse = v => (v === "allow+log" ? "allow" : v);
          assert(gotGood?.verdict === base.verdict && gotEmpty?.verdict === base.verdict &&
            collapse(base.verdict) === ref.effective,
            `I3: ${c} x ${p} x ${u} must match evaluate() (${base.verdict}/${ref.effective}), got good=${gotGood?.verdict} empty=${gotEmpty?.verdict}`);
        }
      }
    }
    for (const [c, p, u] of GRANTED) {
      assert(ev.evaluate(m, c, p, u).verdict === "conditional",
        `I3: evaluate() on ${c} x ${p} x ${u} must return conditional`);
      const cli = spawnSync(process.execPath, [evalPath, c, p, u], {
        encoding: "utf8",
        env: { ...process.env, HOME: goodHome, HIMMEL_CONFIG_DIR: join(goodHome, ".himmel") },
      });
      assert(cli.status === 0 && cli.stdout.split("\t")[0] === "conditional",
        `I3: CLI on ${c} x ${p} x ${u} with good HOME must stay conditional, got status=${cli.status} out=${JSON.stringify(cli.stdout)}`);
    }

    const synUnknownGrant = {
      default: "deny",
      rules: [
        { corpus: "salus", provider: "google-gemini-api", purpose: "inference", verdict: "conditional", condition: "c", grant: "x" },
        { corpus: "salus", provider: "google-gemini-batch", purpose: "inference", verdict: "conditional", condition: "c", grant: Object.create(null) },
      ],
    };
    assert(ev.evaluateOnStation?.(synUnknownGrant, "salus", "google-gemini-api", "inference", goodHome)?.verdict === "deny" &&
      ev.evaluateOnStation?.(synUnknownGrant, "salus", "google-gemini-api", "inference", noFileHome)?.verdict === "deny" &&
      ev.evaluateOnStation?.(synUnknownGrant, "salus", "google-gemini-batch", "inference", goodHome)?.verdict === "deny",
      'synthetic: conditional row with unknown or non-coercible grant must deny');
    const synAllowGrant = {
      default: "deny",
      rules: [
        { corpus: "himmel-code", provider: "google-gemini-api", purpose: "inference", verdict: "allow", grant: "egress.google_private_corpora_ok" },
        { corpus: "himmel-code", provider: "openai-api", purpose: "inference", verdict: "allow", grant: "x" },
      ],
    };
    assert(ev.evaluateOnStation?.(synAllowGrant, "himmel-code", "google-gemini-api", "inference", noFileHome)?.verdict === "allow" &&
      ev.evaluateOnStation?.(synAllowGrant, "himmel-code", "openai-api", "inference", noFileHome)?.verdict === "allow",
      "synthetic: grant on an allow row must stay allow");
    const synShadowed = {
      default: "deny",
      rules: [
        { corpus: "salus", provider: "google-gemini-api", purpose: "inference", verdict: "deny", why: "earlier" },
        { corpus: "salus", provider: "google-gemini-api", purpose: "inference", verdict: "conditional", condition: "c", grant: "egress.google_private_corpora_ok" },
      ],
    };
    assert(ev.evaluateOnStation?.(synShadowed, "salus", "google-gemini-api", "inference", goodHome)?.verdict === "deny" &&
      ev.evaluateOnStation?.(synShadowed, "salus", "google-gemini-api", "inference", noFileHome)?.verdict === "deny",
      "synthetic: a granted row that is not the first match changes nothing");

    for (const p of ["openai-api", "google-gemini"]) {
      for (const c of ["salus", "gmail", "voice-audio"]) {
        for (const u of purposes) {
          assert(ev.evaluateOnStation?.(m, c, p, u, goodHome)?.verdict === "deny" &&
            ev.evaluateOnStation?.(m, c, p, u, noFileHome)?.verdict === "deny",
            `I4: ${c} x ${p} x ${u} must deny in both homes`);
        }
      }
    }
    assert(ev.evaluateOnStation?.(m, "salus", "google-antigravity", "inference", goodHome)?.verdict === "allow" &&
      ev.evaluateOnStation?.(m, "salus", "google-antigravity", "inference", noFileHome)?.verdict === "allow",
      "I5: salus x google-antigravity x inference must stay allow in both homes");

    const grepRes = spawnSync("git", ["grep", "-l", "evaluateOnStation", "--", "scripts", "marketplace"], {
      cwd: repoRoot,
      encoding: "utf8",
    });
    const codeHits = (grepRes.stdout || "").split("\n").map(s => s.trim()).filter(s => /\.(mjs|js|ts|sh|py)$/.test(s)).sort();
    assert(JSON.stringify(codeHits) === JSON.stringify(["scripts/colab/colab-mcp-stdio.py", "scripts/guardrails/egress-matrix-eval.mjs", "scripts/guardrails/test-egress-matrix.mjs", "scripts/lib/google-private-egress.mjs"]),
      `file list: unexpected evaluateOnStation references: ${JSON.stringify(codeHits)}`);
  } finally {
    for (const p of modeRestore) {
      try { chmodSync(p, 0o600); } catch {}
    }
    rmSync(ws, { recursive: true, force: true });
  }
}

{
  const isCell = (r) => r.corpus === "himmel-code" && r.provider === "google-colab" && r.purpose === "training";
  const infIdx = m.rules.findIndex(r => r.corpus === "himmel-code" && r.provider === "google-colab" && r.purpose === "inference");
  const fbIdx = m.rules.findIndex(r => r.corpus === "himmel-code" && r.provider === "google-colab" && r.purpose === "*");
  const cellIdx = m.rules.findIndex(isCell);
  const cellRules = m.rules.filter(isCell);

  assert(purposes.includes("training"), "D1945-a: training must be a registered purpose");
  assert(cellRules.length === 1 && cellRules[0].verdict === "allow" && cellRules[0].grant === undefined &&
    cellRules[0].hard === undefined && String(cellRules[0].why || "").includes("1945"),
    "D1945-a: exactly one himmel-code x google-colab x training plain allow row citing 1945");
  assert(infIdx >= 0 && cellIdx === infIdx + 1 && cellIdx === fbIdx - 1,
    "D1945-a: the training row must sit between the inference allow and the colab fallback deny");
  assert((m.providers["google-colab"]?.note || "").includes("1945"),
    "D1945-a: google-colab provider note must cite 1945");

  const base = structuredClone(m);
  base.rules = base.rules.filter(r => !isCell(r));
  base.purposes = base.purposes.filter(u => u !== "training");
  const cellSpace = [];
  for (const c of [...corpora, "unknown-corpus"]) {
    for (const p of [...providers, "unknown-provider"]) {
      for (const u of new Set([...purposes, "training", "fine-tuning", "batch", "eval", "unknown-purpose", ""])) cellSpace.push([c, p, u]);
    }
  }
  const changedCells = (a, b) => cellSpace
    .filter(([c, p, u]) => ev.evaluate(a, c, p, u).verdict !== ev.evaluate(b, c, p, u).verdict)
    .map(([c, p, u]) => `${c} x ${p} x ${u}`);
  const changed = changedCells(base, m);
  assert(JSON.stringify(changed) === JSON.stringify(["himmel-code x google-colab x training"]),
    `D1945-b: exactly one cell may change, got ${JSON.stringify(changed)}`);
  assert(ev.evaluate(base, "himmel-code", "google-colab", "training").verdict === "deny" &&
    ev.evaluate(m, "himmel-code", "google-colab", "training").verdict === "allow",
    "D1945-b: the changed cell must go deny -> allow");

  const baseFb = base.rules.findIndex(r => r.corpus === "himmel-code" && r.provider === "google-colab" && r.purpose === "*");
  const baseInf = base.rules.findIndex(r => r.corpus === "himmel-code" && r.provider === "google-colab" && r.purpose === "inference");
  const widened = (patch, at) => {
    const w = structuredClone(base);
    w.rules.splice(at, 0, { corpus: "himmel-code", provider: "google-colab", purpose: "training", verdict: "allow", why: "synthetic", ...patch });
    return w;
  };
  assert(changedCells(base, widened({ corpus: "*" }, baseFb)).length > 1,
    "D1945-b self-test: a corpus wildcard widening must change more than one cell");
  assert(changedCells(base, widened({ purpose: "*" }, baseInf)).length > 1,
    "D1945-b self-test: a purpose wildcard widening above the inference allow must change more than one cell");

  for (const c of corpora.filter(c => c !== "himmel-code")) {
    const r = ev.evaluate(m, c, "google-colab", "training");
    assert(r.verdict === "deny", `D1945-c: ${c} x google-colab x training must stay deny, got ${r.verdict}`);
    if (c === "salus" || c === "voice-audio") {
      assert(evaluate(c, "google-colab", "training").rule?.hard === true,
        `D1945-c: ${c} x google-colab x training deny must stay hard`);
    }
  }
  for (const u of ["fine-tuning", "extraction", "unknown-purpose"]) {
    assert(evaluate("himmel-code", "google-colab", u).rule === m.rules[fbIdx],
      `D1945-c: himmel-code x google-colab x ${u} must hit the colab fallback deny`);
    assert(ev.evaluate(m, "himmel-code", "google-colab", u).verdict === "deny",
      `D1945-c: himmel-code x google-colab x ${u} must deny`);
  }
  for (const p of ["google-gemini-api", "google-gemini-batch", "openai-api"]) {
    const hit = evaluate("himmel-code", p, "training");
    assert(hit.effective === "deny" && hit.rule?.provider === p && hit.rule.purpose === "*" &&
      ev.evaluate(m, "himmel-code", p, "training").verdict === "deny",
      `D1945-c: himmel-code x ${p} x training must deny via its own fallback row`);
  }

  const dEvalPath = join(dirname(fileURLToPath(import.meta.url)), "egress-matrix-eval.mjs");
  const dWs = mkdtempSync(join(tmpdir(), "egress-d1945-"));
  try {
    const mkHome = (tag, cfg) => {
      const h = join(dWs, tag);
      mkdirSync(join(h, ".himmel"), { recursive: true });
      if (cfg) writeFileSync(join(h, ".himmel", "config.json"), JSON.stringify(cfg));
      return h;
    };
    const emptyHome = mkHome("empty", null);
    const grantHome = mkHome("grant", { egress: { google_private_corpora_ok: true } });
    for (const h of [emptyHome, grantHome]) {
      assert(ev.evaluateOnStation?.(m, "himmel-code", "google-colab", "training", h)?.verdict === "allow",
        `D1945-d: evaluateOnStation must allow himmel-code x google-colab x training in ${h === emptyHome ? "the empty" : "the granting"} home`);
    }
    const cli = spawnSync(process.execPath, [dEvalPath, "himmel-code", "google-colab", "training"], {
      encoding: "utf8",
      env: { ...process.env, HOME: emptyHome, HIMMEL_CONFIG_DIR: join(emptyHome, ".himmel") },
    });
    assert(cli.status === 0 && cli.stdout.split("\t")[0] === "allow",
      `D1945-d: CLI must exit 0 and print allow first, got status=${cli.status} out=${JSON.stringify(cli.stdout)}`);
  } finally {
    rmSync(dWs, { recursive: true, force: true });
  }
}

{
  const openai = "openai-api";
  const reach = (c, u) => evaluate(c, openai, u).effective;
  assert(reach("himmel-code", "inference") === "allow", "himmel-code x openai-api x inference must pass");
  for (const c of corpora.filter((x) => x !== "himmel-code")) {
    for (const u of [...purposes, "batch", "unknown-purpose"]) {
      assert(reach(c, u) === "deny", `${c} x openai-api x ${u} must be denied`);
    }
  }
  for (const c of ["salus", "gmail", "voice-audio"]) {
    assert(evaluatePolicy(m, c, openai, "inference").verdict === "deny",
      `the shell evaluator must deny ${c} x openai-api x inference`);
  }
  const note = m.providers[openai]?.note ?? "";
  for (const want of ["OPEN_AI_API_ACCOUNT_", "reset_day", "HIMMEL_OPENAI_ACCOUNT", "inference", "named account"]) {
    assert(note.includes(want), `the openai-api provider note must state "${want}"`);
  }
  const rawMatrix = readFileSync(new URL("./egress-matrix.json", import.meta.url), "utf8");
  for (const leaked of ["27th", "100 USD", "OPEN_AI_API_ACCOUNT_A", "station-ops", "ggs-local", "Dots"]) {
    assert(!rawMatrix.includes(leaked), `egress-matrix.json must stay generic: found station-specific "${leaked}"`);
  }
}

if (failures > 0) {
  console.error(`egress-matrix: ${failures} invariant failure(s)`);
  process.exit(1);
}
console.log("egress-matrix: all invariants pass");
