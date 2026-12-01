# The hermes usage report, as one real call wrote it

`hermes-usage.json` is the file hermes wrote for `--usage-file` on one call for the codex critic's model at effort low, reviewing `probe.patch`. Free-text values are cut to an empty string; numbers, booleans and nulls are as written.

Two fields of a launch receipt do not copy a key of this report by name: the receipt's `total_including_auxiliary` is the `total_tokens` inside the report's object of that name, and its `cost_usd` is the report's `estimated_cost_usd`.

- Date: 2026-11-30, the call ran from 17:47:10Z to 17:47:19Z and exited 0.
- Hermes version and commit: 0.23.5 (338508982198582515f46f40eaf8c56bac05bc99), read with the interpreter the call ran on, from the checkout it loaded, `~/.hermes/hermes-agent`.
- Usage option: hermes took `--usage-file` and wrote the file.
- Keys: `estimated_cost_usd`, `cost_status`, `cost_source`, `input_tokens`, `output_tokens`, `cache_read_tokens`, `cache_write_tokens`, `reasoning_tokens`, `total_tokens`, `api_calls`, `model`, `provider`, `session_id`, `completed`, `partial`, `interrupted`, `turn_exit_reason`, `failed`, `service_tier`, `auxiliary` (an object: the seven counters, `total_tokens`, `by_task`), `total_including_auxiliary` (an object: `estimated_cost_usd`, `total_tokens`, `api_calls`); kept: cost_status, model, provider
- Reported spelling: model `gpt-6.2-sol` and provider `openai-codex`, each byte-equal to the codex row of `scripts/cr/critics.json`.
- Applied effort: no key looks like one; `reasoning_tokens` is a count (0 on this call) and `service_tier` is the billing tier that was asked for (null here).
- Gateway: a `hermes gateway run` process (unit `hermes-gateway.service`, pid 2313253, started 17:03:45Z) was in the process list at 17:47:10Z, straight before the call, and at 17:47:19Z, straight after it, the same process both times; whether it served the call cannot be told from outside.
