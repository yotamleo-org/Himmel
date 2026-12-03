# Working in Himmel with Gemini

In standalone Gemini CLI, read the repository’s root `AGENTS.md` before starting
the task if it was absent from startup context. Antigravity already loads it.

For a Himmel dispatch, open the first message with `ROUTE: <kind>` and use an
effort supported by `scripts/lanes/route.mjs` for the selected model and profile.
In Antigravity, set `thought_level` to the requested effort. Use guarded T3
threads for agent work. Scripted headless Gemini calls require the repository’s
`headless-gemini-ok` justification.

Respect file-access decisions and the egress policy in
`scripts/guardrails/egress-matrix.json`. Keep credentials and other sessions’
private files outside task context.
