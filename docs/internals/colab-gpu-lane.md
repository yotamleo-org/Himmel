# Colab GPU Lane and Post-Critic Shadow Confidence Annotator

Reference guide for running bounded fine-tuning jobs on Google Colab Pro+ GPU compute units through the local MCP bridge and scoring post-critic code-review findings locally on CPU.

## Architecture Overview

The lane separates offline GPU model training from zero-VRAM local CPU inference:

1. **Colab MCP Stdio Bridge (`scripts/colab/colab-mcp-stdio.py`)** — Speaks Streamable HTTP JSON-RPC (`application/json` and `text/event-stream` SSE) to `https://colaboratory.googleapis.com/mcp`, resolves short-lived OAuth tokens strictly in memory via `gcloud auth application-default print-access-token`, reconciles orphaned runtimes across interrupted processes, reattaches kernel executions across transient HTTP `502`/`503`/`504` or `DEADLINE_EXCEEDED` stream cuts, and attempts `delete_runtime` teardown, then verifies the listing, for work wrapped in `ColabRuntimeSession` (a failed teardown is reported and can be retried; it is not guaranteed). The plain `--stdio` loop only forwards requests: it provisions and tears down nothing. The endpoint must be `https` (`--url` and `COLAB_MCP_URL` refuse anything else), transport failures while reading a response become JSON-RPC errors, and Jupyter contents paths are percent-encoded per segment. A response is read at most 64 MiB per SSE event or JSON body, a POST ends at its own terminal response without waiting for the server to close the stream, an expired MCP session (404 with an `Mcp-Session-Id`) is reinitialized once, and a runtime proxy token the proxy rejects (401 or 403) is refreshed once through `get_runtime`. A `create_args` entry never replaces the provisioning `requestId`.
2. **Context-Aware CR Dataset Exporter (`scripts/cr/export-cr-training-data.py`)** — Reconstructs the reviewed diff hunk and surrounding file prologue/function context strictly at the reviewed commit `head` (never post-review fix commits), separates rationale-backed labels (`real_defect`, `nit_concession`, `disproved_with_reason`) from boilerplate dispositions, groups records by whole PR, branch ticket chain, and critic-agnostic claim fingerprint before splitting chronologically (`train` / `val` / `test_pr`), excludes all commits and hunks overlapping the frozen `scripts/eval/review-panel/` benchmark (the export fails closed when the benchmark key is missing, malformed or carries no exclusion signal, and fixture lines are matched against both the diff hunk and the surrounding context), reads git objects with replace refs disabled, and writes enriched local splits. Claim and reason prose is scrubbed of credential-shaped tokens, home paths, email addresses and references to private trees before it is written. Splits are assigned in time order by cluster, and `val` is filled whenever there are three or more clusters. A nonempty remote bundle is written only when the four gates under "Corpus and Egress Rules" pass; any failure exits `2` and keeps the local splits.
3. **Post-Critic Shadow Annotator (`scripts/cr/prefilter-rerank.py`)** — Runs quantized INT8 ONNX cross-encoder inference locally on CPU (`CUDA_VISIBLE_DEVICES=""`) after a critic produces findings and before author triage. Blocking findings (`crit`, `imp`) and escape-tagged findings (`escape_class`, `fu_class`) are structurally protected (`keep_blocking` / `keep_protected`); a finding whose severity is missing or unrecognized is never scored (`keep_unscored`, `protected_reason: "unknown_severity"`); only suggestion-tier (`sug`) findings can receive `shadow_demote_sug` or `shadow_suppress_reraise` annotations. These change nothing in the review output unless active mode is on (see "Active mode"). The runtime network guard replaces `socket.create_connection`, `socket.socket.connect` and `connect_ex` with functions that raise. It is best effort and not a sandbox: datagram `sendto`, native extensions that open their own sockets and child processes are not covered. `CUDA_VISIBLE_DEVICES=""` keeps inference off the GPU.

## Authentication and Quota Hygiene

- Configure Application Default Credentials and default GCP project once on the workstation:
  - `COLAB_QUOTA_PROJECT` overrides the quota project header (`X-Goog-User-Project`); when unset, `scripts/colab/colab-mcp-stdio.py` reads `gcloud config get-value project`.
  - Never read or log raw credential files on disk; `AdcTokenProvider` caches short-lived access tokens in process memory only and `redact_secrets` scrubs both OAuth (`ya29.*`) and runtime proxy (`X-Colab-Runtime-Proxy-Token`) tokens from errors and diagnostics.
- **GPU Scheduling Window (`08:00–15:00 CET`):**
  - During European daytime (`08:00–15:00 CET`, off-peak US Pacific), `G4` (96 GB Blackwell) and `A100` (`SHAPE_STANDARD` / `SHAPE_HIGHMEM`) runtimes allocate reliably with minimal contention.
  - During European night (`00:00–07:00 CET`, US peak), `G4` and standard `A100` pools frequently return `Precondition check failed.`; `ColabRuntimeSession` tries only the accelerators the caller passes, in order (one `T4` by default), and every candidate uses the one shape the caller configured. It never changes the shape or the pool on its own, so name the `L4`/`T4` fallbacks and the `SHAPE_HIGHMEM` shape yourself.
  - **Retrain readiness (run in the `08:00–15:00 CET` window):** pick a native-bf16 GPU (`A100` or `G4`); a `T4` emulates bf16 and collapses training. Train 3 epochs at a learning rate of `1e-5` to `2e-5`. Before promoting, check that the exported `tokenizer.json` carries no fixed-length padding (`prefilter-rerank.py` clears it anyway). Promote only when held-out fp32 and INT8 validation and test AUC both beat the installed baseline, then swap `~/.himmel/models/cr-prefilter/`.
- **Zero-Bleed Runtime Teardown:**
  - Always wrap remote GPU work in `ColabRuntimeSession`, which journals active runtime IDs under `~/.himmel/state/colab-active-runtimes.json`, reaps dead-PID orphans it journaled before provisioning, and on exit attempts to delete its own runtime and then checks the listing. The check fails if its own runtime is still listed or, when the session holds a runtime id and `verify_zero_active` is on (the default), if any other runtime is still active. Teardown is an attempt with verification, not a guarantee; after a failure, calling `close()` again retries it. Every journal update takes an exclusive lock on `colab-active-runtimes.json.lock`, so two sessions on one workstation never overwrite each other's entries. `SIGINT` and `SIGTERM` raise `SystemExit` and the teardown runs while the stack unwinds; a signal that arrives during teardown is ignored so the teardown can finish.
  - Orphan reaping deletes only runtime ids recorded in the lane's own journal. Normal teardown deletes the session's own in-memory runtime id (recorded in the journal once create returns it). If the session acquired a runtime id and other runtimes remain active (with `verify_zero_active` on, the default), teardown fails and names each id without deleting it; a dead journal entry whose `delete_runtime` call fails is kept in the journal. A dead entry that never recorded a runtime id is reaped only when `list_runtimes` succeeds and returns nothing at all (the dead pid proves no session still owns it, the empty listing proves no runtime exists); with any runtime listed, or a failed listing, it stays and is reported on stderr, never reaped by guess. The journal records each entry's endpoint and quota project, and a session reaps only entries from its own endpoint and account. A create that timed out, was interrupted by a signal, or returned no runtime id keeps its journal row, even when a later retry is rejected with `FAILED_PRECONDITION`; only a rejection that follows no ambiguous attempt clears the row. A journal path that is not a regular file is refused.
  - **Long jobs.** `ColabRuntimeSession.execute_code_watched` (used by `run_bounded_inference`) runs `execute_code` on a worker thread and passes its streamed output to `watch_job_progress`: every notification the runtime sends is progress. The job warns every 30 minutes (`warn_after_s`), and is killed only after `stall_abort_s` (30 minutes by default) without any output, or at `hard_cap_s` when a caller sets one; override them through `progress_opts`. A killed job raises `ColabJobStalledError`, and `delete_runtime` still runs. The sender then skips deleting `himmel-infer/<job>/` over the busy kernel, because the runtime deletion removes it. A long job that prints nothing for the stall window is killed, so have it print progress, or have it touch a file and pass that path as `progress_opts={"heartbeat_path": "himmel-infer/<job>/alive"}`: the watcher then also reads the file's `last_modified` from the runtime's Jupyter contents API every poll (metadata only, so it works while the kernel is busy), and a changing value counts as progress. A missing file or a failed read counts as no progress.
  - **Where the 30-minute kill is.** No code in this repository kills a Colab job at a fixed 30-minute wall clock; the only 30-minute default is the no-output stall window above. The repository's own limits are the per-request HTTP timeout (`--timeout`, 900 s, one `execute_code` call; a cut stream is reattached up to three times) and, for the new watcher, the stall and hard-cap windows above. A job killed at about 30 minutes while it is still producing output therefore comes from outside the repository, most likely the harness that launches the bridge (a background Bash task cap in Claude Code); it was not confirmed here, and it has to be raised or avoided where it is set.
  - Post-job verification:

```bash
python3 scripts/colab/colab-mcp-stdio.py --list-runtimes
```

  - Operator-only destructive recovery, never part of routine verification: `--delete-all-runtimes` removes every runtime on the account, including ones this lane did not create.

```bash
python3 scripts/colab/colab-mcp-stdio.py --delete-all-runtimes
```

## Corpus and Egress Rules

- For the CR training exporter, the ledger corpus is `himmel-code` (public repo rulings only), with exactly one training egress cell open: `himmel-code` x `google-colab` x `training`. Fine-tuning, extraction and every other training corpus stay closed (bounded `inference` cells are governed separately under "Bounded inference sender" below). Never export `salus`, `voice-audio`, `gmail`, `luna-personal`, `handovers/` or any other private corpus for Colab training.
- `scripts/cr/export-cr-training-data.py` requires an output directory that does not already exist. It creates that directory with mode `0700` and writes the local splits with mode `0600` first. The local splits always keep every record, label, `diff_hunk` and `surrounding_context`.
- A nonempty remote bundle passes four gates, in this order. Any failure exits `2`, leaves the local splits and writes no `colab_export/` and no manifest:
  1. **Secret scan available.** `--no-gitleaks` or an unreadable repo `.gitleaks.toml` refuses.
  2. **Egress matrix.** `node scripts/guardrails/egress-matrix-eval.mjs himmel-code google-colab training` must print exactly `allow`. Any other verdict, a nonzero exit, a timeout or a missing `node` refuses. The matrix, evaluator and gitleaks config come from the exporter's own checkout, never from `--repo` or an environment variable.
  3. **Published claims only.** Every fetch and push URL of `origin` must be the public `yotamleo-org/Himmel` repository on `github.com`. A claim goes remote only when both its head commit and the diff base it was built from are reachable from `refs/himmel-public/*`. Other claims stay local and are counted in the manifest as `remote_excluded_unpublished_head` and `remote_excluded_unpublished_base`. The exporter never fetches. Fill the namespace yourself before exporting:

     ```bash
     git fetch https://github.com/yotamleo-org/Himmel.git '+refs/heads/*:refs/himmel-public/heads/*' '+refs/pull/*/head:refs/himmel-public/pull/*'
     ```

     The literal URL keeps the namespace's provenance independent of what `origin` pointed at. It is not `refs/remotes/origin/*` because a push through a `pushurl` updates that namespace, and `git fetch --prune origin` deletes its `pr/*` refs. Nothing prunes or pushes into `refs/himmel-public/*`.
  4. **Per-claim secret scan.** Each remote record's encoded line and its decoded free-text fields are staged under `claim-scan/` beside a control token and scanned by gitleaks with `--ignore-gitleaks-allow`. A flagged claim is excluded individually and counted in `claim_scan.excluded` and `excluded_secret_scan`; the bundle is refused only when every claim is flagged, or on a missing control finding, a timeout or any unexpected result. The bundle is then written to `colab_export.uncertified/`, scanned again, and renamed to `colab_export/` only if clean. The manifest is written last.
- Refusal messages carry fixed text, counts, row ids, gitleaks rule ids and verdict words only. They never carry claim text, code context, scanner or git output, evaluator notes or URLs.
- Remote records carry only the `REMOTE_FIELDS` allowlist in the exporter. Every other ledger field stays local.
- **Upload rule.** Upload `colab_export/` only beside a manifest whose `claim_scan.control` is `true` and whose `claim_scan.scanned - claim_scan.excluded` equals `remote_records`. Never upload the local splits, `claim-scan/`, `claim-scan-report.json` or `colab_export.uncertified/`; they hold claim text and stay local.
- An empty dataset still produces an empty `colab_export/` and a manifest with `remote_records: 0`; it makes no matrix or git call.

### Bounded inference sender

The bridge is a generic transport, so a prompt sent through it carries no corpus check. `run_bounded_inference` in `scripts/colab/colab-mcp-stdio.py` is the one sender that checks the data kind first. Run it from the CLI with the prompt on stdin; the prompt never goes on the command line:

```bash
python3 scripts/colab/colab-mcp-stdio.py --infer --corpus himmel-code --purpose inference --model <model-id> < prompt.txt
```

- **Explicit corpus and purpose.** Both are required, and the purpose must be `inference`: the sender refuses `training`, `stt` and every other purpose even where the matrix opens it for another route. `model` must be a plain model id.
- **Matrix and station switch.** It evaluates `corpus x google-colab x purpose` with `evaluateOnStation` from `scripts/guardrails/egress-matrix-eval.mjs`, in this checkout, against the passwd home. A corpus the matrix does not list, a `deny`, a missing `node`, a timeout or unparsable output refuses. The conditional `salus`, `gmail` and `voice-audio` cells need `egress.google_private_corpora_ok` set to `true` in `~/.himmel/config.json`; without it they are refused. There is no environment override. A refusal happens before any Colab call: no runtime is created, no token is requested, nothing is uploaded.
- **Ledger before sending.** One line is appended to `~/.himmel/colab-egress.jsonl` (mode `0600`, no symlinks) before the runtime is created: `ts`, `host`, `corpus`, `provider`, `purpose`, `verdict` and the prompt's byte count. It holds no prompt, no response and no path. If the line cannot be written, the send is refused.
- **What it leaves on the runtime.** The prompt is uploaded to `himmel-infer/<job>/prompt.txt` relative to the kernel working directory, a fixed script reads it and writes `response.txt` beside it, and the response is downloaded. The prompt text is never placed in the executed code. Model weights land in the runtime's own cache.
- **Teardown.** Whatever happens, the sender deletes `himmel-infer/<job>/` on the runtime, then deletes the runtime through `ColabRuntimeSession`. The returned report has `files_undeleted` (paths it could not confirm gone) and `runtime_cleanup_error`; either one set prints a `cleanup incomplete` line on stderr and makes `--infer` exit `1`. Check such a runtime with `--list-runtimes`. A failed run raises `ColabInferenceError` carrying the same report.

The tests run against a local stub Colab endpoint with synthetic text only: a `salus` prompt without the switch is refused with zero stub calls; with the switch it reaches the stub once, leaves one content-free ledger line written before the first Colab call, and leaves no files or runtime; unopened corpus and purpose cells are refused in both switch states.

```bash
python3 scripts/cr/export-cr-training-data.py --out-dir "$TMPDIR/cr-training-export"
```

The exporter also reads the compacted archives beside the ledger (`cr-critic-scores.*.jsonl.zst`) and keeps each identical row once. It needs `zstd` when an archive exists, and it exits `2` if it cannot read one.

## Local Weights Cache and Shadow Scoring

Quantized INT8 ONNX weights live outside git under `~/.himmel/models/cr-prefilter/` (overridable via `HIMMEL_CR_PREFILTER_DIR`):

- `model_int8.onnx` — dynamically quantized INT8 sequence-classification cross-encoder (`Alibaba-NLP/gte-reranker-modernbert-base`, Apache 2.0, `143.71 MB`).
- `tokenizer.json` — fast Rust tokenizer vocabulary and merge table (`max_length: 768`).
- `calibration.json` — `model_id`, `max_length`, and validation-calibrated `threshold` (`>= 95%` recall on rationale-backed `real_defect` rows). Note that uncalibrated dynamic INT8 quantization compresses GeGLU outlier activations on ModernBERT (`r = 0.825` vs bf16 logits), so `calibration.json` must always be calibrated on the exported ONNX artifact's own validation scores (or paired with static calibration / FP16 ONNX when higher precision is required). Without `calibration.json` the scorer still runs with a default threshold, and every annotated row and the summary report `calibration_status: "uncalibrated"`; scored runs with a calibration file report `"calibrated"`, and runs that score nothing report `"not_scored"`.
- `.venv/` — optional isolated Python environment (`uv venv ~/.himmel/models/cr-prefilter/.venv` with `onnxruntime` and `tokenizers`); `prefilter-rerank.py` automatically re-execs into this interpreter when system Python lacks `onnxruntime`.

`prefilter-rerank.py` calls `tokenizer.no_padding()` after loading `tokenizer.json` and rejects any encoding longer than `max_length` before ONNX inference, so a `tokenizer.json` that persists fixed padding cannot inflate the ModernBERT attention memory. Upstream ModernBERT `save_pretrained()` writes fixed padding (for example `Fixed: 128` or `Fixed: 8000`), so every exported `tokenizer.json` needs this guard. A non-positive `max_length` in `calibration.json` fails closed.

Measured single-finding CPU inference latency on an AVX-512 workstation (`CPUExecutionProvider`, 8 intra-op threads, zero GPU VRAM, up to `768` tokens of claim + diff hunk + surrounding function context) is `273.6 ms` p50 and `414.8 ms` p95 (`~2.5–3.5 s` for a typical 8–10 finding PR review round).

On a fresh clone where `~/.himmel/models/cr-prefilter/model_int8.onnx` is absent, `prefilter-rerank.py` degrades gracefully (`backend_status: "noop_missing_weights"`, exit `0`), preserving all findings untouched.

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

#### Shadow log and live verdict eval (Phase 3)

Add `--shadow-log <path>` (or set `HIMMEL_CR_PREFILTER_SHADOW_LOG`; conventional path `~/.himmel/state/cr-prefilter-shadow.jsonl`) and `--pr <n>` to append one content-free row per finding: `ts`, `pr`, `head`, `finding_id`, `model_sha256`, `threshold`, `raw_score`, `predicted_action` (`keep` at or above the threshold, `demote` below it, `unscored` when there is no backend score or the severity is unknown), `severity`, `calibration_status`, `mode` (`shadow` or `active`), `action`, `protected_reason` and `annotation`. No claim text, path or code is written. A missing `calibration.json` marks the rows `uncalibrated`, and the eval leaves them out of its rates.

Three of these fields answer different questions:

- `predicted_action` is the model's own call. It ignores the crit/imp/escape protection, so critical-defect recall is measurable.
- `action` is what the protection rules allowed (`keep_blocking`, `keep_protected`, `shadow_demote_sug`, ...), with `protected_reason`.
- `annotation` is what the scorer did with the tag: `written` (into the `--panel-markdown` file), `not_written` (eligible, but no file was tagged) or `none`. `written` does not prove anyone read it: the caller can still discard the file.

Rows written before these fields existed stay readable and report `unknown`.

```bash
python3 scripts/cr/prefilter-rerank.py \
  --eval-shadow ~/.himmel/state/cr-prefilter-shadow.jsonl \
  --ledger "$(git rev-parse --git-common-dir)/cr-critic-scores.jsonl"
```

The report joins on the full head and `finding_id`. It expands an abbreviated head only when the prediction and ledger inputs together contain one matching full head. A ledger `amend` applies in time order, and only to the finding with the same head, id, branch, artifact and perspective (a branchless amend that matches several branches is ambiguous). It reads the one ledger file you pass, not the compacted archives.

The top-level `precision`, `recall` and `fp_cut_pct` (disproved findings the model would have demoted) cover all severities. `critical_defect_recall` covers only critical findings. These measures treat `agreed`, `fixed` and `deferred` as real and `disproved` as a false positive. That is a proxy, stated in `proxy_definition`: an accepted or deferred finding is not a verified defect.

- `suggestions.by_prediction` isolates suggestions per group (`keep`, `demote`, `unscored`, `uncalibrated`, `ambiguous`), counting `agreed`, `fixed`, `disproved`, `deferred`, `unresolved`, `missing` and `ambiguous`. `resolved` is `agreed + fixed + disproved`; `disproved_rate` is `disproved / resolved`, or `null` when nothing is resolved.
- `suggestions.severity_only_baseline` pools `keep` and `demote`: the disproved rate you get with no model. Compare each group against it.
- `actions_by_prediction` sets each prediction group, all severities, against the recorded `action` and `annotation`.
- `counts.input_rows` equals `excluded_unkeyed + superseded_rows + shadow_rows`, and `shadow_rows` equals `joined` plus the excluded, unmatched, unresolved and `ambiguous` counts.
- Collisions are not guessed. For scored, calibrated rows, `counts.ambiguous` includes ambiguous head prefixes, conflicting verdicts or severities, amendments that cannot distinguish findings on the same branch, and conflicting predictions. Uncalibrated and unscored rows stay in their respective exclusion counts even when ledger entries conflict. The report leaves `critical_defect_recall` null when a scored ledger collision could hide a critical finding.

#### Active mode

The default is active mode: the Round-0 panel (`scripts/cr/panel-first-pass.sh`) logs scores and tags demoted suggestions.

- **On:** the default (`HIMMEL_CR_PREFILTER_MODE` unset, or `active`).
- **Off:** set `HIMMEL_CR_PREFILTER_MODE=shadow` in the environment that runs `/pr-check`; the findings print unchanged. Any other value is shadow mode too, with a warning.

In active mode a `sug` finding that a calibrated model would demote is printed with `[prefilter-demoted]` before its `[file:line]` citation and does not count as blocking. It is never removed. `crit` and `imp` findings are never tagged, whatever the score. A missing or uncalibrated model, a scorer error or a timeout leaves the findings unchanged. Shadow rows are logged in both modes.

Run the hermetic test suites:

```bash
bash scripts/quiet-run.sh suite -- bash scripts/cr/test-prefilter-rerank.sh
python3 -m unittest scripts/colab/test-colab-mcp-stdio.py
python3 -I scripts/cr/test-export-cr-training-data.py
```
