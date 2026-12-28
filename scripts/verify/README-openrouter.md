# Slim OpenRouter LLM lane

Checks that himmel's framework handles a real model reply: structured JSON, tool
calls, a hook refusal, receipt and verdict lines, a diff summary and error
recovery. Assertions are structural, never prose matching. Three families
(Claude, OpenAI, Gemini), pinned cheap models, one provider each, no fallback.

Run it nightly, before a release or on demand. It is never a per-PR gate.

## Key

Dedicated key `OPENROUTER_TEST_API_KEY` with a monthly cap set at OpenRouter:

    bash scripts/lib/himmel-secrets put OPENROUTER_TEST_API_KEY

`OPENROUTER_API_KEY` is never read and is not a fallback.

## Host run

    bash scripts/verify/openrouter-slim-runner.sh --family all --billed

The key lives only in the loopback proxy the runner starts. The artifact is
`~/.himmel/verify/<head-sha>/llm-slim.json` (`schema: 1`, `tier: "T3-llm"`).

## Nightly run on GitHub

`.github/workflows/model-nightly.yml` runs all three families every night and on
dispatch, from main only, through `scripts/ci/model-nightly.sh`. The key is the
secret `OPENROUTER_TEST_API_KEY` of the GitHub environment `model-checks`, which
must allow the branch `main` only, and it needs a spending limit at OpenRouter.
It must not be a repository secret. Without it the run is red and says
`no key set`. A red run opens a `ci-red` issue.

No other workflow may name that environment or that secret, and this one takes
only its schedule and a dispatch: never a pull request, push or workflow_run
trigger (`scripts/ci/test-model-nightly-workflow.sh` fails on one). The run log
is public, so the job blanks amounts from the runner's output.

## VM run

The key never enters a guest. The host runs the proxy, the guest gets a one-run
token (`CANARY-OR-RUN-<hex>`). On the Linux station one command does the whole
run on a free `himmel-ar` clone:

    bash scripts/vm/llm-slim-vm.sh --family all --billed

It then powers the guest off, snapshots it, scans every file of the VM for the
key and the token, reverts the clone and writes
`~/.himmel/verify/<head-sha>/llm-slim-vm.json`. A marker the guest wrote must be
visible to that scan, or the run fails. The scan reads raw bytes, so it finds a
value stored contiguously; it backs up the guarantee that the key is never sent,
it does not replace it.

By hand, for another guest:

    bash scripts/verify/openrouter-slim-runner.sh --family all --billed --host-proxy --port-file "$PORT_FILE" &

Read `port` and `token` from the port file, forward the port into the guest with
`ssh -R <port>:127.0.0.1:<port>`, then run in the guest, with
`HIMMEL_SLIM_PROXY_TOKEN` set to the token:

    bash scripts/verify/openrouter-slim-runner.sh --family all --billed --proxy "http://127.0.0.1:<port>"

Kill the proxy when the guest is done. It also exits when the shell that started
it exits, and after 15 minutes. Start it with the same `--family` the guest runs:
only those models are accepted.

## Limits

Per run: `MAX_RUN_USD` 0.25, 128 output tokens per call, one call per case per
family. Per day: `MAX_DAILY_USD` 1, summed in
`~/.himmel/verify/openrouter-daily-spend.jsonl`. The key's balance and cap must
be at least `OPENROUTER_MIN_CREDIT_USD` (0.5). `--help` lists every setting.

## Not covered

OpenRouter cannot exercise Anthropic subscription OAuth or the 5-hour bank.
