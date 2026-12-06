# HIMMEL-10944 (historical intake audit, 2026-11-24)

289 open tickets never reach a worker because the dispatcher cannot read
their file scope. Seven were in the active release, four High, 15
operator-directed. A ticket can pass the seven-section filing check without
a parseable write scope. The dispatcher holds it; a held item is not the
same as an in-progress item or a blocked dependency. A held High or old
ticket should reach the chief rather than silently disappear into a digest.

The operator asked to find comparable tickets and close the admission gap.
Relevant files in the historical system are
`marketplace/plugins/himmel-ops/scripts/ticket-policy.mjs` and
`scripts/handover/chief-kit/next-dispatchable.sh`. A no-code ticket is valid
when it explicitly says no code. Do not treat every blocked ticket as
malformed or automatically dispatch held work.
