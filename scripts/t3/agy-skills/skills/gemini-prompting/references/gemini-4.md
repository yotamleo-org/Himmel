# Gemini 4 prompt design

Give the agent an outcome it can verify. Identify the authoritative files or
records, what it may change, and what counts as completion. For example, an
invoice extraction task can specify the source documents, the output fields,
how to represent a missing amount, and a check that each total matches its
line items. Validate structured output in the application that consumes it.

## Choose effort for the task

Start with the effort assigned by the caller. When tuning a difficult task,
compare the results against the same acceptance check. Carbon supports low,
medium and high, with medium as the API default. Neon and Hydrogen also support
xhigh and default to high. For Hydrogen, try a bounded extraction or planned edit before assigning
a larger job. Tool access and role eligibility come from the host.

[Google’s Carbon guide](https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/guides/gemini-4-carbon) · [Google’s Neon guide](https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/guides/gemini-4-neon) · [Google’s Hydrogen guide](https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/guides/gemini-4-hydrogen)

## Reuse a long prompt

When many requests use the same material, keep stable instructions, schemas
and shared reference text first. Put the changing record, question or timestamp
after that prefix. For instance, send the same extraction schema and product
catalogue before each new invoice. Keep file and tool-definition ordering
consistent between requests.

On Google’s hosted Carbon, Neon and Hydrogen models, shared prefixes of at least
4,096 tokens qualify for implicit caching. Each model has its own cache:
warming a prefix on Carbon does not warm it on Hydrogen. A request can still
hit an existing prefix on the destination model. Compare cached input tokens
in the usage metadata on repeated calls to the same model. Keep short tasks
short. A CLI or T3 session may expose different telemetry.

[Google Cloud cache overview](https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/context-cache/context-cache-overview) · [Worked multi-model example](https://medium.com/google-cloud/a-practical-guide-to-prompt-caching-in-gemini-4-6c9137118052)

## Examples for further reading

PrompTessor publishes separate worked prompts for [Carbon](https://promptessor.com/blog/gemini-4-carbon-prompting-guide), [Neon](https://promptessor.com/blog/gemini-4-neon-prompting-guide), [Hydrogen](https://promptessor.com/blog/gemini-4-hydrogen-prompting-guide) and [3.8 Flash](https://promptessor.com/blog/gemini-3-8-flash-prompting-guide).
