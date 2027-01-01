# Codex's own schemas for a hook's answer

- **From:** the program file of `codex-cli` 0.180.0 (npm package `@openai/codex`, Linux x64), which carries them as text; copied unchanged on 24 December 2026. OpenAI publishes Codex under the Apache License 2.0.
- **Used by:** `scripts/hooks/test-codex-run-hook.sh`, which checks every refusal of `.codex/codex-hook-adapter.sh` against them.
- **When Codex moves to a new version:** nothing turns red by itself, because CI has no Codex. Take the two texts out of the new program file (search it for `permission-request.command.output` and `pre-tool-use.command.output`), replace the copies, write the new version here, and run the suite. If a row turns red, repair the adapter.
