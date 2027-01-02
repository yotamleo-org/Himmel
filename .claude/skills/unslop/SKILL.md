---
name: unslop
description: Cut AI tells from any writing. Runs only on request.
disable-model-invocation: true
---

> **Vendored, pinned to a commit.** Source: `cursor/plugins` (pstack), commit
> `a5edb84a705ff364f9892d4489bde657e4a99cfe`, path `pstack/skills/unslop/SKILL.md`.
> License: MIT, (c) 2026 Lauren Tan; full text in
> [`scripts/docs/licence-records.md`](../../../scripts/docs/licence-records.md#vendored-skill-unslop-mit-lauren-tan).
> Rule 13 is dropped (see the gap at that number), and rules 28 and 33 apply only to
> documents written for a human reader, never routine replies. Deviations and re-sync
> notes: [`VENDORED.md`](VENDORED.md).

# Unslop

Edit text to remove AI patterns. Scan for the patterns below, then rewrite. Preserve meaning and match the intended tone.

Rule numbers are stable ids that other skills cite. A removed rule leaves a gap.

3. No trailing "-ing" phrases that add no fact ("highlighting...", "ensuring...").
5. No vague attributions ("experts believe"). Name the source or delete.
7. No AI vocabulary: additionally, crucial, delve, enhance, foster, landscape, pivotal, showcase, testament, underscore, vibrant.
8. Say "is" or "has", not "serves as", "stands as", "boasts", "features".
9. No "not just X, but Y". State the point.
10. Don't force ideas into threes.
11. One name per thing. Repeat it.
12. No "from X to Y" unless X and Y sit on a real scale.
14. A colon goes before a list or an example, never mid-sentence as a connector.
15. Don't bold every proper noun or acronym.
16. No bold label and colon that restates its line ("**Performance:** Performance improved..."). A bold lead-in that ends in a period and adds new detail is fine.
17. Sentence case headings.
18. No decorative emojis.
19. Straight quotes.
20. No chatbot phrases ("I hope this helps!", "Let me know if...").
22. No praise or agreement openers. Respond directly.
23. Cut filler. "In order to" becomes "to". Delete "it is important to note that".
24. One hedge at most: "may".
25. No generic conclusions. State specific plans or facts.
26. No abstract metaphor nouns: substrate, wedge, vector, nexus, primitive, harness, surface, scaffolding, paradigm, ratchet, north star, flywheel. Use the concrete word.
27. Say what it does, not how it feels. Name the mechanism or the number. Cut a sentence that could appear unchanged in another project's docs.
28. One idea per sentence. Split a sentence the reader has to reread. *himmel scope: applies to documents written for a human reader (PR bodies, ADRs, handovers, tickets) — not routine interactive replies, which the Concise output style already governs.*
29. Active voice. Name the actor unless it is unknown or doesn't matter.
30. Cut adverbs or use a stronger verb. Give the number.
31. Use the plain word: "use", not "utilize" or "leverage".
32. No metaphor, aphorism, personified code, or figurative verb where a literal phrase exists.
33. Write whole sentences with their articles and verbs. Spell out arrows and abbreviations. *himmel scope: applies to documents written for a human reader (PR bodies, ADRs, handovers, tickets) — not routine interactive replies, which the Concise output style already governs.*
