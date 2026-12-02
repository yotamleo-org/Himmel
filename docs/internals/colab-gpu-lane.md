# Colab GPU Lane and Post-Critic Shadow Confidence Annotator

Reference guide for public-code inference on Google Colab Pro+ GPU compute units through the local MCP bridge and scoring post-critic code-review findings locally on CPU.

## Architecture Overview

The lane separates hosted public-code GPU inference from local CPU shadow scoring with no GPU VRAM:

1. **Colab MCP Stdio Bridge (`scripts/colab/colab-mcp-stdio.py`)** — Speaks Streamable HTTP JSON-RPC (`application/json` and `text/event-stream` SSE) to `https://colaboratory.googleapis.com/mcp`, resolves short-lived OAuth tokens strictly in memory via `gcloud auth application-default print-access-token`, and checks the declared corpus and purpose before sending. The default stdio loop forwards requests; only work wrapped in `ColabRuntimeSession` reconciles journaled orphans, reattaches kernel executions across transient errors, and attempts verified teardown of its own runtime.
2. **Context-Aware CR Dataset Exporter (`scripts/cr/export-cr-training-data.py`)** — Reconstructs the reviewed diff hunk and surrounding file prologue/function context strictly at the reviewed commit `head` (never post-review fix commits), separates rationale-backed labels (`real_defect`, `nit_concession`, `disproved_with_reason`) from boilerplate dispositions, groups records by whole PR, branch ticket chain, and critic-agnostic claim fingerprint before splitting chronologically (`train` / `val` / `test_pr`), excludes all commits and hunks overlapping the frozen `scripts/eval/review-panel/` benchmark, and writes enriched local splits. Any nonempty remote export refuses with exit `2`.
3. **Post-Critic Shadow Annotator (`scripts/cr/prefilter-rerank.py`)** — Runs quantized INT8 ONNX cross-encoder inference locally on CPU (`CUDA_VISIBLE_DEVICES=""`, library offline flags and Python's `socket.create_connection` helper disabled). This is not an OS network sandbox and does not block native library sockets. Blocking findings (`crit`, `imp`) and escape-tagged findings (`escape_class`, `fu_class`) are structurally protected (`keep_blocking` / `keep_protected`); only suggestion-tier (`sug`) findings can receive `shadow_demote_sug` or `shadow_suppress_reraise` annotations.

## Authentication and Quota Hygiene

- Configure Application Default Credentials and default GCP project once on the workstation:
  - `COLAB_QUOTA_PROJECT` overrides the quota project header (`X-Goog-User-Project`); when unset, `scripts/colab/colab-mcp-stdio.py` reads `gcloud config get-value project`.
  - Never read or log raw credential files on disk; `AdcTokenProvider` caches short-lived access tokens in process memory only and `redact_secrets` scrubs both OAuth (`ya29.*`) and runtime proxy (`X-Colab-Runtime-Proxy-Token`) tokens from errors and diagnostics.
  - Endpoint overrides must use HTTPS on `colaboratory.googleapis.com`; redirects are refused. A session-expiry response clears the previous MCP session so the next managed call initializes again instead of blindly replaying the failed operation.
- **GPU Scheduling Window (`08:00–15:00 CET`):**
  - During European daytime (`08:00–15:00 CET`, off-peak US Pacific), `G4` (96 GB Blackwell) and `A100` (`SHAPE_STANDARD` / `SHAPE_HIGHMEM`) runtimes allocate reliably with minimal contention.
  - During European night (`00:00–07:00 CET`, US peak), `G4` and standard `A100` pools frequently return `Precondition check failed.`; `ColabRuntimeSession` tries caller-supplied accelerator candidates using the same configured shape, and only moves to another candidate after a definitive rejection.
- **Zero-Bleed Runtime Teardown:**
  - Always wrap remote GPU work in `ColabRuntimeSession`, which journals active runtime IDs under `~/.himmel/state/colab-active-runtimes.json`, reconciles dead-PID entries before provisioning, and attempts to delete its own runtime on exit. A successful teardown requires confirming the runtime is absent; failures retain unresolved journal state for recovery.
  - Orphan reaping deletes only runtime ids recorded in the lane's own journal. Normal teardown deletes the session's own in-memory runtime id (recorded in the journal once create returns it). If the session acquired a runtime id and other runtimes remain active (with `verify_zero_active` on, the default), teardown fails and names each id without deleting it; a dead journal entry that never recorded a runtime id is removed only after a successful empty inventory, otherwise reported and kept. No runtime is deleted by guess.
  - Journal updates are serialized. New entries record the endpoint and quota project; reconciliation leaves entries from a different recorded endpoint or project and named legacy entries without scope untouched. A quota project is not proof of ADC principal identity; accounts sharing a quota project require manual care.
  - Post-job verification:

```bash
python3 scripts/colab/colab-mcp-stdio.py --corpus himmel-code --purpose inference --list-runtimes
```

  - Operator-only destructive recovery, never part of routine verification: `--delete-all-runtimes` removes every runtime on the account, including ones this lane did not create.

```bash
python3 scripts/colab/colab-mcp-stdio.py --corpus himmel-code --purpose inference --delete-all-runtimes
```

## Corpus and Egress Rules

- A public repository path or a successful secret scan does not authorize free-form claim prose for remote export. Restoring remote export requires a separate corpus ruling, egress-matrix permission and claim scanning.
- Never export `salus`, `voice-audio`, `gmail`, `luna-personal`, or `handovers/` content to Colab.
- The bridge requires an explicit `--corpus himmel-code --purpose inference` (or the corresponding client constructor arguments). It checks the egress matrix before requests and runtime proxy transfers, and writes a content-free receipt to `~/.himmel/state/colab-egress.jsonl` before sending. All other declarations, including missing/unknown kinds and station-granted private data, are refused by this narrower bridge policy. The declaration is the caller's assertion that all request and file content is public; this is not a content classifier. Training and fine-tuning are not permitted.
- `scripts/cr/export-cr-training-data.py` requires an output directory that does not already exist. It creates that directory with mode `0700` and writes local splits with mode `0600`. Nonempty splits get no manifest and must stay local; the invocation below then exits `2`. Only an empty dataset can produce an empty bundle and a success manifest:

```bash
python3 scripts/cr/export-cr-training-data.py --out-dir "$TMPDIR/cr-training-export"
```

## Local Weights Cache and Shadow Scoring

Quantized INT8 ONNX weights live outside git under `~/.himmel/models/cr-prefilter/` (overridable via `HIMMEL_CR_PREFILTER_DIR`):

- `model_int8.onnx` — dynamically quantized INT8 sequence-classification cross-encoder (`Alibaba-NLP/gte-reranker-modernbert-base`, Apache 2.0, `143.71 MB`).
- `tokenizer.json` — fast Rust tokenizer vocabulary and merge table (`max_length: 768`).
- `calibration.json` — `model_id`, `max_length`, and validation-calibrated `threshold` (`>= 95%` recall on rationale-backed `real_defect` rows). Note that uncalibrated dynamic INT8 quantization compresses GeGLU outlier activations on ModernBERT (`r = 0.825` vs bf16 logits), so `calibration.json` must always be calibrated on the exported ONNX artifact's own validation scores (or paired with static calibration / FP16 ONNX when higher precision is required).
- `.venv/` — optional isolated Python environment (`uv venv ~/.himmel/models/cr-prefilter/.venv` with `onnxruntime` and `tokenizers`); `prefilter-rerank.py` automatically re-execs into this interpreter when system Python lacks `onnxruntime`.

Measured single-finding CPU inference latency on an AVX-512 workstation (`CPUExecutionProvider`, 8 intra-op threads, zero GPU VRAM, up to `768` tokens of claim + diff hunk + surrounding function context) is `273.6 ms` p50 and `414.8 ms` p95 (`~2.5–3.5 s` for a typical 8–10 finding PR review round).

On a fresh clone where `~/.himmel/models/cr-prefilter/model_int8.onnx` is absent, `prefilter-rerank.py` degrades gracefully (`backend_status: "noop_missing_weights"`, exit `0`), preserving all findings untouched.
Weights without `calibration.json` produce `noop_uncalibrated`; unknown severities remain unscored.

### CLI Usage

Score a JSONL findings file or a `critic-panel.sh` Markdown transcript in shadow mode:

```bash
python3 scripts/cr/prefilter-rerank.py \
  --input-jsonl findings.jsonl \
  --output-jsonl annotated.jsonl \
  --repo . \
  --head HEAD

python3 scripts/cr/prefilter-rerank.py \
  --panel-markdown panel-output.md \
  --output-jsonl annotated-panel.jsonl
```

Run the hermetic test suites:

```bash
bash scripts/quiet-run.sh suite -- bash scripts/cr/test-prefilter-rerank.sh
python3 -m unittest scripts/colab/test-colab-mcp-stdio.py
python3 -m unittest scripts/cr/test-export-cr-training-data.py
```
