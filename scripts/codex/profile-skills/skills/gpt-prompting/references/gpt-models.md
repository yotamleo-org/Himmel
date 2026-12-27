# GPT models

Only what differs between models. Effort comes from the route
(`node scripts/lanes/route.mjs routes`), not from the brief. Migration notes and limits:
`docs/internals/lane-calibration.md`, the "Prompting GPT-6.3 Astra" section.

OpenAI's pages were read on 2026-12-27:
[6.3 guide](https://developers.openai.com/api/docs/guides/latest-model/gpt-6.3-astra#prompting-best-practices),
[6.2 guide](https://developers.openai.com/api/docs/guides/latest-model/gpt-6.2-astra#prompting-best-practices)
(Astra and Sol), [GPT-6 guide](https://developers.openai.com/api/docs/guides/latest-model/gpt-6-astra#prompting-best-practices)
(the whole GPT-6 family, Terra and Luna included; its behaviours were observed on GPT-6 Astra).

| Model | Put in the brief | Source |
|---|---|---|
| `gpt-6.3-astra` (default) | For unattended work: how to verify the result, room to try another approach, and ask before delivering a different result than asked. | 6.3 guide |
| `gpt-6.2-astra` | It may propose a next step and wait: say what it may assume and that it must not end with the task incomplete. It is terse by default, so name what the report contains instead of "be concise". For UI, name the imagery and typography. | 6.2 guide |
| `gpt-6.2-sol` | The same as 6.2 Astra. | 6.2 guide |
| `gpt-6.1-terra` (UI and browser) | The screens and states, the screenshot that proves them, and how much testing the change needs. | GPT-6 guide; the screenshot is himmel's own rule |
| `gpt-6-luna` (leaf) | Exact file paths, the expected change, the command that proves it and the output shape. No open-ended judgement. | himmel's own rule |

For every GPT-6 family model (GPT-6 guide): an instruction in a skill or `AGENTS.md` can
make it pause, so say in the brief what wins over what. Say when to use subagents. Say
which tests to run, so a small change does not get a broad run.
