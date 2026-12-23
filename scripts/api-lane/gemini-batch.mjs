#!/usr/bin/env node
// Gemini Batch API runner: many tool-free prompts in ONE batchGenerateContent job at the table's batch rate
// (half the standard rate), for non-interactive callers only (it waits for the whole batch). Same roster, key file,
// cap and reserve / settle ledger as gemini-api.mjs.
//
// Usage: node gemini-batch.mjs --requests-file F --model M --max-budget-usd N --corpus C --purpose P  (no other flags)
//        F is JSONL, one {"key": "<id>", "prompt": "<text>"} per line; a key is 1 to 64 of A-Z a-z 0-9 _ . : - and
//        unique. At most 8 MiB. stdout is one JSON line per request in file order:
//        {"key", "ok": true, "result"} or {"key", "ok": false, "error"} (an incomplete answer adds "result").
// Env:   as gemini-api.mjs, plus [HIMMEL_GEMINI_POLL_MS=<ms>] the poll interval (default 30000).
//        HIMMEL_API_CALL_TIMEOUT_S is how long the run waits for the batch (default 3600); at that age a best-effort
//        cancel is sent and the reservation stays unknown. Batch reservations use the ledger's `batch` job kind, so
//        they hold maximum_usd until reconciled, never zero-sweep, persist submission intent before create and the
//        provider batch name on create, and remain inline-only (no Gemini Files uploads; output files/ refs from
//        validated 2xx create or poll responses are deleted best-effort in finally once settled, failed DELETE is
//        reported on stderr, unsettled files are retained with a stderr note for reconciliation, and input file refs
//        are never deleted).
// The spend is bounded before the request: every request gets the same maxOutputTokens, derived from the budget, the
//        batch output price and an upper bound of all the inputs. A cached input token is billed at the batch input
//        rate (the price page states no batch cache rate), so the cost is never understated.
// Exit:  0 the batch succeeded (a request may still be ok false); 1 the batch failed or its usage is unusable (cost
//        unknown, the reservation is marked unknown; a create refused with non-key 4xx except 408/409 settles at 0),
//        or ledger settlement failed after emitting priced results (reported on stderr for reconciliation);
//        2 a refusal before any request; 6 the key was rejected (on create or poll);
//        124 the wait timed out.
import { createHash } from 'node:crypto';
import { dirname, resolve } from 'node:path';
import { creditState } from '../lib/api-credit-state.mjs';
import { admitPrivate, DEFAULT_BASE_URL, stationEgressEnv } from '../lib/google-private-egress.mjs';
import {
  Refusal, preReservationPathScan, checkModel, finish, keyRejected, launchContext, microText, oneLine, out, parseBudget,
  readInputFile, refuse, reserve, textOf, unknownNote, usageOf, warnLedger, warnSettle,
} from './gemini-api.mjs';

const MAX_OUT_CAP = 65536;
const MIN_OUT = 16;
const FILE_REF_RE = /^files\/[A-Za-z0-9_-]{1,128}$/;

function parseArgs(argv) {
  const o = { file: '', model: '', budget: '', corpora: [], purpose: '' };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const flags = { '--requests-file': 'file', '--model': 'model', '--max-budget-usd': 'budget', '--corpus': 'corpora', '--purpose': 'purpose' };
    const flag = Object.hasOwn(flags, a) ? flags[a] : undefined;
    if (!flag) refuse(`unsupported flag ${a.slice(0, 40)}`);
    const v = argv[++i];
    if (v === undefined || v.startsWith('--')) refuse(`${a} needs a value`);
    if (flag === 'corpora') o.corpora.push(v);
    else o[flag] = v;
  }
  if (!o.file) refuse('--requests-file is required');
  if (!o.corpora.length) refuse('--corpus is required');
  o.corpora = [...new Set(o.corpora)];
  if (!o.purpose) refuse('--purpose is required');
  checkModel(o.model);
  o.budgetMicro = parseBudget(o.budget);
  return o;
}

function parseRequests(text) {
  const items = [];
  const seen = new Set();
  text.split('\n').forEach((raw, i) => {
    if (!raw.trim()) return;
    let r;
    try { r = JSON.parse(raw); } catch { refuse(`line ${i + 1} is not valid JSON`); }
    if (!r || typeof r.key !== 'string' || !/^[A-Za-z0-9_.:-]{1,64}$/.test(r.key) || typeof r.prompt !== 'string' || !r.prompt.trim()) {
      refuse(`line ${i + 1} needs a "key" and a non-empty "prompt"`);
    }
    if (seen.has(r.key)) refuse(`duplicate key ${r.key}`);
    seen.add(r.key);
    items.push({ key: r.key, prompt: r.prompt });
  });
  if (items.length === 0) refuse('no requests in the requests file');
  return items;
}

function collectFileRefs(payload, refs) {
  const candidates = [
    payload?.response?.responsesFile,
    payload?.response?.fileName,
    payload?.metadata?.output?.responsesFile,
  ];
  for (const c of candidates) {
    if (typeof c === 'string' && FILE_REF_RE.test(c)) refs.add(c);
  }
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function main() {
  const o = parseArgs(process.argv.slice(2));
  const env = process.env;
  const ctx = launchContext(env, o.model);
  const { letter, timeoutS, apiBase } = ctx;
  const stationBase = env.HIMMEL_GEMINI_BASE_URL || DEFAULT_BASE_URL;
  const egress = { corpora: o.corpora, purpose: o.purpose, provider: 'google-gemini-batch', env };
  const guard = { ...egress, stationEnv: stationEgressEnv(env, stationBase, refuse) };
  const { real: realFile, text: reqText } = readInputFile(o.file, '--requests-file', (real) => {
    preReservationPathScan({ ...guard, texts: [], files: [o.file, real] });
  });
  const items = parseRequests(reqText);
  preReservationPathScan({ ...guard, texts: items.flatMap((it) => [it.key, it.prompt]), files: [o.file, realFile] });
  const bytes = items.reduce((total, item) => total + Buffer.byteLength(item.prompt), 0);
  const jobId = `gemini-batch-${Date.now()}-${process.pid}`;
  admitPrivate({ ...egress, account: letter, bytes, items: items.length, jobId, baseUrl: stationBase,
    inputDirs: [process.cwd(), dirname(resolve(o.file)), dirname(realFile)], refuse });
  const { ledgerEnv, key, price } = ctx.load();

  const inputUpper = BigInt(bytes + items.length * 256);
  const room = o.budgetMicro * 1000n - inputUpper * price.batchInput;
  let maxOut = room > 0n && price.batchOutput > 0n ? room / (BigInt(items.length) * price.batchOutput) : 0n;
  if (maxOut > BigInt(MAX_OUT_CAP)) maxOut = BigInt(MAX_OUT_CAP);
  if (maxOut < BigInt(MIN_OUT)) refuse('budget too small for these prompts and model');

  const corpus = o.corpora.length === 1 ? o.corpora[0] : [...o.corpora].sort();
  const intent = createHash('sha256')
    .update(JSON.stringify({ model: o.model, corpus, purpose: o.purpose, items }))
    .digest('hex');
  reserve(ledgerEnv, jobId, o.budgetMicro, { kind: 'batch', intent });

  const deadline = Date.now() + timeoutS * 1000;
  const headers = { 'x-goog-api-key': key, 'Content-Type': 'application/json' };
  const call = async (method, url, body) => {
    const res = await fetch(url, { method, headers, redirect: 'error', ...(body ? { body: JSON.stringify(body) } : {}),
      signal: AbortSignal.timeout(Math.max(1, deadline - Date.now())) });
    const text = await res.text();
    let data = null;
    try { data = JSON.parse(text); } catch { data = null; }
    return { status: res.status, data, text };
  };
  const unknown = (why) => {
    const note = unknownNote('gemini-batch', jobId, ledgerEnv);
    process.stderr.write(`gemini-batch: ${why}; ${note}\n`);
    return 1;
  };

  const fileRefs = new Set();
  let settled = false;
  try {
    const requests = items.map((it) => ({
      request: { contents: [{ role: 'user', parts: [{ text: it.prompt }] }], generationConfig: { maxOutputTokens: Number(maxOut) } },
      metadata: { key: it.key },
    }));
    let created;
    try {
      created = await call('POST', `${apiBase}/models/${o.model}:batchGenerateContent`,
        { batch: { display_name: jobId, input_config: { requests: { requests } } } });
    } catch (e) {
      if (e?.name === 'TimeoutError') {
        const note = unknownNote('gemini-batch', jobId, ledgerEnv);
        process.stderr.write(`gemini-batch: create timed out after ${timeoutS}s; ${note}\n`);
        return 124;
      }
      return unknown(`create failed before a response (${oneLine(e?.cause?.code || e?.name || 'network error', key)})`);
    }
    if (created.status < 200 || created.status >= 300) {
      const message = oneLine(created.data?.error?.message ?? created.text, key);
      if (created.status >= 500 || created.status === 408 || created.status === 409) {
        return unknown(`create failed (HTTP ${created.status}): ${message}`);
      }
      settled = warnSettle('gemini-batch', creditState('settle', { id: jobId, usd: '0', completion: 'verified' }, ledgerEnv));
      if (keyRejected(created.status, created.data)) {
        const rejOk = warnLedger('gemini-batch', 'key-rejected', creditState('key-rejected', {}, ledgerEnv));
        process.stderr.write(`gemini-batch: account ${letter} rejected the key${rejOk ? '' : ' (failed to mark key rejected)'}\n`);
        return 6;
      }
      process.stderr.write(`gemini-batch: create failed (HTTP ${created.status}): ${message}\n`);
      return 1;
    }
    const name = created.data?.name;
    if (typeof name !== 'string' || !/^batches\/[A-Za-z0-9_-]{1,128}$/.test(name)) return unknown('create returned no batch name');
    collectFileRefs(created.data, fileRefs);
    let opRecorded = false;
    const recordOp = () => {
      if (opRecorded) return;
      const rec = creditState('operation', { id: jobId, operation: name }, ledgerEnv);
      if (rec.verdict === 'PROCEED') opRecorded = true;
      else process.stderr.write(`gemini-batch: warning: failed to record batch ${name} on ${jobId} (${rec.reason ?? rec.verdict})\n`);
    };
    recordOp();

    const pollMs = /^[1-9][0-9]{0,6}$/.test(env.HIMMEL_GEMINI_POLL_MS ?? '') ? Number(env.HIMMEL_GEMINI_POLL_MS) : 30000;
    let done = null;
    while (Date.now() < deadline) {
      recordOp();
      const r = await call('GET', `${apiBase}/${name}`).catch(() => null);
      if (r && r.status >= 200 && r.status < 300 && r.data) collectFileRefs(r.data, fileRefs);
      if (r && r.status >= 200 && r.status < 300 && r.data?.done === true) { done = r.data; break; }
      if (r && keyRejected(r.status, r.data)) {
        const note = unknownNote('gemini-batch', jobId, ledgerEnv);
        const rejOk = warnLedger('gemini-batch', 'key-rejected', creditState('key-rejected', {}, ledgerEnv));
        process.stderr.write(`gemini-batch: account ${letter} rejected the key during poll; batch ${name}: ${note}${rejOk ? '' : ' (failed to mark key rejected)'}\n`);
        return 6;
      }
      if (r && r.status >= 400 && r.status < 500 && r.status !== 429) return unknown(`poll failed (HTTP ${r.status}): ${oneLine(r.data?.error?.message ?? r.text, key)}`);
      await sleep(Math.min(pollMs, Math.max(0, deadline - Date.now())));
    }
    if (!done) {
      recordOp();
      let cancel = 'the cancel request failed';
      try {
        const c = await fetch(`${apiBase}/${name}:cancel`, { method: 'POST', headers, body: '{}', redirect: 'error', signal: AbortSignal.timeout(5000) });
        cancel = c.ok ? 'cancel requested' : `the cancel request was refused (HTTP ${c.status})`;
      } catch (e) { cancel = `the cancel request failed (${oneLine(e?.cause?.code || e?.name || 'network error', key)})`; }
      const note = unknownNote('gemini-batch', jobId, ledgerEnv);
      process.stderr.write(`gemini-batch: batch ${name} still running after ${timeoutS}s; ${cancel}; ${note}\n`);
      return 124;
    }

    const state = done.metadata?.state;
    if (state !== 'BATCH_STATE_SUCCEEDED') {
      return unknown(`batch ended ${oneLine(state ?? 'in an unknown state', key)}${done.error?.message ? `: ${oneLine(done.error.message, key)}` : ''}`);
    }

    const list = done.response?.inlinedResponses?.inlinedResponses;
    if (!Array.isArray(list)) return unknown('the batch carried no inlined responses');
    const byKey = new Map(list.map((r) => [r?.metadata?.key, r]));
    if (list.length !== items.length || byKey.size !== items.length || items.some((it) => !byKey.has(it.key))) {
      return unknown(`the batch answered ${list.length} of ${items.length} requests, not one per key`);
    }
    let nano = 0n, okCount = 0;
    const lines = [];
    for (const it of items) {
      const r = byKey.get(it.key);
      if (r?.response) {
        const t = usageOf(r.response.usageMetadata);
        if (!t) return unknown(`the response for ${it.key} carried no usable usage`);
        nano += BigInt(t.prompt) * price.batchInput + BigInt(t.answer + t.thinking) * price.batchOutput;
        const reason = r.response.candidates?.[0]?.finishReason;
        if (reason === 'STOP') { okCount += 1; lines.push({ key: it.key, ok: true, result: textOf(r.response) }); }
        else lines.push({ key: it.key, ok: false, result: textOf(r.response), error: `incomplete: ${oneLine(r.response.promptFeedback?.blockReason ?? reason ?? 'unknown', key)}` });
      } else if (r.error) {
        lines.push({ key: it.key, ok: false, error: oneLine(r.error.message ?? 'request failed', key) });
      } else return unknown(`the answer for ${it.key} carried neither a response nor an error`);
    }
    const costMicro = (nano + 999n) / 1000n;
    recordOp();
    settled = warnSettle('gemini-batch', creditState('settle', { id: jobId, usd: microText(costMicro), completion: 'verified' }, ledgerEnv));
    creditState('key-ok', {}, ledgerEnv);
    await out(process.stdout, lines.map((l) => `${JSON.stringify(l)}\n`).join(''));
    if (!settled) {
      process.stderr.write(`gemini-batch: ${okCount} of ${items.length} requests ok, cost ${microText(costMicro)} USD (warning: ledger settlement failed for reservation ${jobId})\n`);
      return 1;
    }
    process.stderr.write(`gemini-batch: ${okCount} of ${items.length} requests ok, cost ${microText(costMicro)} USD\n`);
    return 0;
  } finally {
    for (const fileRef of fileRefs) {
      if (!settled) {
        process.stderr.write(`gemini-batch: note: keeping Gemini file ${fileRef} for reconciliation (reservation ${jobId} is unsettled)\n`);
        continue;
      }
      try {
        const del = await fetch(`${apiBase}/${fileRef}`, {
          method: 'DELETE',
          headers: { 'x-goog-api-key': key },
          redirect: 'error',
          signal: AbortSignal.timeout(5000),
        });
        if (!del.ok) {
          const delText = await del.text().catch(() => '');
          let delData = null;
          try { delData = JSON.parse(delText); } catch { delData = null; }
          process.stderr.write(`gemini-batch: warning: failed to delete Gemini file ${fileRef} (HTTP ${del.status}): ${oneLine(delData?.error?.message ?? delText, key)}\n`);
        }
      } catch (e) {
        process.stderr.write(`gemini-batch: warning: failed to delete Gemini file ${fileRef} (${oneLine(e?.cause?.code || e?.name || 'network error', key)})\n`);
      }
    }
  }
}

main().then(finish, async (e) => {
  if (e instanceof Refusal) {
    process.stderr.write(`gemini-batch: refused: ${e.message}\n`);
    return finish(2);
  }
  process.stderr.write(`gemini-batch: internal error: ${oneLine(e?.message ?? e, '')}\n`);
  return finish(1);
});
