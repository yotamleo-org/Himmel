---
name: sharpen
description: "Make a task deeper, not bigger, then rewrite the prompt. Use for /sharpen."
disable-model-invocation: true
---

<!-- Vendored from cursor/plugins pstack/skills/sharpen/SKILL.md at 0b46ec399d55f2829e88822998f53b84944837d3 (MIT, (c) 2026 Lauren Tan; ../../LICENSE). Deviations: preserve the approved scope, require experiments to stay within authorized work, and produce a draft only at intake. See ../../VENDORED.md. -->

For Himmel intake, preserve the operator's outcome, constraints and write scope. Propose observations or experiments in the rewritten prompt; do not run them, file tickets or change scope during refinement. If evidence cannot resolve a product preference, leave it for the operator. Once the draft has concrete methods and independent proof, stop refining.

I want a deeper version of this task, not a bigger one. Before rewriting it, do four things:

1. Say what a top professional in this field would do here that I'm not asking for.
2. Name the rawest material they would start from instead of what has already been digested for me.
3. Name the specific methods and tools they would use.
4. Say what, other than you or me, would show the result is right.

Then rewrite my prompt to ask for exactly that.

Have the rewritten prompt ask the agent to prototype any choice an experiment can settle and recommend an option based on what it observed. Leave product or preference choices that no experiment can settle for me to make.
