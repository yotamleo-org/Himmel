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
import { readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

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
    assert(res.effective === "deny" && res.rule && res.rule.hard === true,
      `voice-audio x google-antigravity x ${u} must be HARD deny`);
  }
  for (const c of corpora.filter(x => !agyAllowed.includes(x))) {
    for (const u of purposes) {
      assert(evaluate(c, "google-antigravity", u).effective === "deny",
        `${c} x google-antigravity x ${u} must deny`);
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
  const salusAllowProviders = m.rules.filter(r => r.corpus === "salus" && (r.verdict === "allow" || r.verdict === "allow+log")).map(r => r.provider).sort();
  assert(JSON.stringify(salusAllowProviders) === JSON.stringify([...salusSix].sort()),
    `salus allow rows must name exactly the six ruled providers, got ${JSON.stringify(salusAllowProviders)}`);
  for (const p of providers.filter(x => !salusSix.includes(x) && x !== "local-ollama" && x !== "ollama-cloud").concat(["brand-new-provider", "xai", "grok", "github-copilot"])) {
    for (const u of purposes) {
      assert(evaluate("salus", p, u).effective === "deny", `salus x ${p} x ${u} must deny (not one of the six ruled harnesses)`);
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
  for (const p of ["cursor", "grok-harness", "copilot-cli"])
    assert(typeof m.providers[p]?.region === "string" && m.providers[p].region.length > 0, `provider ${p} must declare a region`);
}

const mcpReadProviders = ["openai-chatgpt", "xai-grokbot"];
const mcpReadCorpora = ["luna-clippings", "luna-personal", "himmel-code", "operator-repos", "jira-mirror", "roadmap-plan", "skill-index"];
for (const p of mcpReadProviders) assert(providers.includes(p), `provider ${p} must be declared`);
assert(purposes.includes("luna-mcp-read"), "purpose luna-mcp-read must be declared");
assert(!purposes.includes("luna-mcp-write"), "purpose luna-mcp-write must not be declared yet");
assert(!m.rules.some(r => r.purpose === "luna-mcp-write"), "no rule may name luna-mcp-write yet");
{
  const readRules = m.rules.filter(r => r.purpose === "luna-mcp-read");
  assert(readRules.length === 15, `exactly 15 rules may name luna-mcp-read, got ${readRules.length}`);
  for (const r of readRules.filter(x => x.corpus !== "gmail"))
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
      for (const u of purposes.filter(x => x !== "luna-mcp-read").concat(["luna-mcp-write"])) {
        const { effective, rule } = evaluate(c, p, u);
        assert(effective === "deny", `${c} x ${p} x ${u} must deny (luna-mcp-read is the only open purpose), got ${effective}`);
        if (c === "himmel-code")
          assert(rule && rule.verdict === "deny" && rule.corpus === "himmel-code" && rule.provider === p && rule.purpose === "*",
            `himmel-code x ${p} x ${u} must deny via the EXPLICIT himmel-code x ${p} x * deny row, not the himmel-code wildcard allow, got ${rule ? `${rule.corpus} x ${rule.provider} x ${rule.purpose} = ${rule.verdict}` : "default"}`);
      }
    }
    for (const c of corpora.filter(x => !mcpReadCorpora.includes(x) && x !== "gmail")) {
      for (const u of purposes) {
        assert(evaluate(c, p, u).effective === "deny", `${c} x ${p} x ${u} must deny (not a qmd read corpus)`);
      }
    }
    for (const c of ["salus", "voice-audio"]) {
      for (const u of purposes) {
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
    assert(salusIdx >= 0 && salusIdx < readIdx, `the salus hard wildcard must precede every ${p} luna-mcp-read row`);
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
assert(m.rules.filter(r => r.corpus === "gmail").length === 2, "gmail must have exactly the grokbot read row and the wildcard deny");
for (const p of providers) {
  for (const u of purposes) {
    const open = p === "xai-grokbot" && u === "luna-mcp-read";
    const { effective, rule } = evaluate("gmail", p, u);
    assert(effective === (open ? "allow" : "deny"), `gmail x ${p} x ${u} must ${open ? "allow" : "deny"}, got ${effective}`);
    if (open) assert(rule && rule.corpus === "gmail" && rule.provider === p && rule.purpose === u && rule.hard === undefined,
      `gmail x ${p} x ${u} must be open via its OWN literal row`);
  }
}
{
  assert(evaluate("gmail", "xai-grokbot", "luna-mcp-read").rule?.verdict === "allow+log", "gmail x xai-grokbot x luna-mcp-read must be allow+log (a ledger line per call)");
  assert(evaluate("gmail", "anthropic", "inference").effective === "deny", "gmail x anthropic x inference must deny: only Grokbot reads the mail");
  assert(evaluate("gmail", "openai-chatgpt", "luna-mcp-read").effective === "deny", "gmail x openai-chatgpt x luna-mcp-read must deny: only Grokbot reads the mail");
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
        assert(got.effective === want.effective && (got.rule?.hard === true) === (want.rule?.hard === true),
          `${c} x ${p} x ${u} must match anthropic (${want.effective}${want.rule?.hard ? " hard" : ""}), got ${got.effective}${got.rule?.hard ? " hard" : ""}`);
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
      assert(res.effective === "deny" && res.rule?.hard === true, `voice-audio x ${p} x ${u} must stay HARD deny`);
      assert(evaluate("gmail", p, u).effective === "deny", `gmail x ${p} x ${u} must stay deny (open question, out of scope)`);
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

if (failures > 0) {
  console.error(`egress-matrix: ${failures} invariant failure(s)`);
  process.exit(1);
}
console.log("egress-matrix: all invariants pass");
