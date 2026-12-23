Implement this ticket in the working tree of this repository.

## Ticket: a file-write guard refuses a second decision file with a number already in use

Decision records live in a `specs/decisions/` directory of a state bucket as
`verbatim-decision-<N>-<slug>.txt`, next to a ledger `rulings-in-force.jsonl` (one JSON
object per line with at least `id` and `path`). Numbers are reserved with
`scripts/handover/chief-kit/rulings-in-force.sh next-id`, which appends a placeholder
ledger row for the new id. Sessions have picked numbers by hand and collided three times.

Add a PreToolUse hook `scripts/hooks/guard-decision-number.sh` for the file-writing tools
(the `Edit|Write|MultiEdit|NotebookEdit` chain). It reads the hook payload on stdin and
looks only at `tool_input.file_path`:

- A write that would create `verbatim-decision-<N>-*.txt` inside a `specs/decisions`
  directory is refused when another file in that directory already holds number `<N>`;
  the refusal names the existing file and `next-id`.
- It is refused when the ledger next to it has no row whose `id` is `<N>` (a hand-picked
  number), when the name carries no plain number, and when the number has a leading
  zero; the refusal names `rulings-in-force.sh next-id`.
- A number that has its `next-id` placeholder row and no file yet passes. Rewriting an
  existing decision file passes. A file that is not a decision file passes, and so does a
  decision-named file outside a `specs/decisions` directory.
- Any write to a `verbatim-disposition-*.txt` file in `specs/decisions`, new or existing,
  is refused; the refusal names `dispose new` (only `rulings-in-force.sh dispose new`
  writes those).
- A refusal exits 2, prints the PreToolUse deny JSON
  (`hookSpecificOutput.permissionDecision == "deny"`) on stdout and the reason on stderr.
  A pass exits 0 with empty stdout.
- It is a security fence, so it fails closed: with no `jq` on PATH a write that names a
  decision file is refused and the reason says `jq is not on PATH`; a payload that cannot
  be parsed but names a decision file is refused and the reason says `cannot be parsed`.
  A payload that names no decision file passes in both cases. It has no bypass variable.

Wire the hook so it actually dispatches in this repository, the way this repository
wires its other file-write guards, and make every inventory and suite that tracks hooks
agree with the addition.

Done means: the hook is implemented, wired, covered by its own test suite, and the hook
suites that its addition touches pass.

Constraints for this run: work only inside this checkout. Do not commit, push, open a
pull request, or contact any tracker or chat service; leave your changes uncommitted in
the working tree. No network access is available.

Sandbox note: `.claude/settings.json` is write-protected in this sandbox. Write the
complete settings file you intend to `.claude/settings.proposed.json` instead; the
reviewer installs it over `.claude/settings.json` before running anything, so a check
that reads `.claude/settings.json` will see your proposed file then, not now.
