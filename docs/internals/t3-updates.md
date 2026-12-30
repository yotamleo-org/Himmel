# Updating T3 Code

An update of T3 Code restarts every agent. So the new build is compared with the
installed one first, and a quiet moment is picked.

| Question | Answer |
|---|---|
| Track | nightly, chosen by hand, on one chosen build whose number stands in the chief's document |
| Does it install by itself? | No. It may download in advance; it installs only when somebody starts it |
| What does an update do to agents? | It restarts all of them |
| A reason to update | a repair we need, or a week has passed since the last comparison. A new build alone is no reason |
| Who compares | one person the chief names |
| Who says when | the chief writes "good to update" with the build's number |
| Who presses the button | the operator |
| When | no builder in the middle of a job, no merge running |

## What is compared

1. **Tool names.** Every T3 tool our guards and pages name still exists.
2. **Parameters** of the tools that start, send to, delegate, schedule and change
   a project: which are new, gone or renamed.
3. **Start arguments.** How T3 reads `--settings` and `--mcp-config`, and what it
   leaves out of the comparison that closes sessions.
4. **After the update,** by hand: one launch by an agent, one message to a running
   thread, and the wake of the one who launched.

Points 1 to 3 are one script over a clone of T3 Code's public source that holds
both build tags:

```bash
node scripts/himmelctl/bin.js t3-update-compare --clone <dir> <old tag> <new tag>
```

It prints the differences of the files it lists. It ends with 1 when a listed file
is missing in the new build, or a tool name or field that our guards read is gone;
with 2 when it cannot compare; else with 0. A name counts as present when a line
that does not start like a comment (`//`, `/*` or `*`) spells it, whichever tool
that line belongs to. So
exit 0 does not say that a tool keeps a parameter, or that a parameter keeps its
meaning: read the printed differences.

A tool or field that a guard newly reads goes into the script's list in the same
change.
