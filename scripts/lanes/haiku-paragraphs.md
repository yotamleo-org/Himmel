# Haiku 5.5 prompting paragraphs

The two paragraphs Anthropic's Haiku 5.5 prompting guide asks for, kept once.
`node scripts/lanes/route.mjs table --lint` fails a helper file that a Haiku row
names and that lacks its paragraph word for word (whitespace aside): the
keep-working paragraph for every such file, the real-check paragraph also for a
file whose tools can edit. Source: `docs/internals/lane-calibration.md`, "Prompting a
Haiku 5.5 child".

<!-- keep-working:start -->
Keep working until everything asked for is done; stop to ask only when you cannot go on.
<!-- keep-working:end -->

<!-- real-check:start -->
Before reporting a change as done, run a real check that exercises it and quote the result.
<!-- real-check:end -->
