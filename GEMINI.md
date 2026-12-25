# Working in Himmel with Gemini

In standalone Gemini CLI, read the repository’s root `AGENTS.md` before starting
the task if it was absent from startup context. Antigravity already loads it.

In Antigravity, set `thought_level` to the dispatch's effort. Use guarded T3
threads for agent work: `swarm`, `run_workflow`, `schedule`, `define_subagent`
and `manage_subagents` are refused in a Himmel lane, and an `invoke_subagent`
that may write needs `Workspace: "branch"`. Scripted headless Gemini calls
require the repository’s `headless-gemini-ok` justification.

Respect file-access decisions and the egress policy in
`scripts/guardrails/egress-matrix.json`. Keep credentials and other sessions’
private files outside task context.
