---
name: reframe
description: "Teach the expert words for what the operator is building, borrow words from neighboring fields that solved the same problem, then rewrite their description with them. Use for /reframe."
disable-model-invocation: true
---

<!-- Vendored from cursor/plugins pstack/skills/reframe/SKILL.md at ee0b0d82edfc0b352f78943a4703b7866d0f98e6 (MIT, (c) 2026 Lauren Tan; ../../LICENSE). Deviations: use Himmel's canonical glossary and leave material goal choices to the operator; intake is draft-only. See ../../VENDORED.md. -->

For Himmel intake, check `docs/glossary.md` first. Teach new terminology without editing the glossary; domain-modeling owns canonical terms. Keep the original goal and scope. If different interpretations change the work materially, present the alternatives and leave that choice to the operator. Produce a draft, not a ticket write or implementation.

Teach the operator the expert words for what they are building. Start from their own files, code and description, not a summary.

If their description could name more than one problem, first list the two or three problems it could be, each with the one term that names it and the sign that would tell it apart from the others. Then teach the words for the most likely one and say why you picked it.

1. Give 8 to 12 terms, ranked by how much each would change what gets built. For each, give the word and its meaning in one plain sentence, the part of their description it names, one real project, paper or system that uses it that way, with a link, and what it lets them ask an agent for.
2. Pick 2 or 3 neighboring fields that solved the same shape of problem under other names. For each, say what carries over, where the analogy breaks, and which terms come back.
3. Name what they didn't mention but should care about.
4. Rewrite their description with the new words.

Open every link and confirm it uses the term that way. Cut any citation you can't confirm. No padding.
