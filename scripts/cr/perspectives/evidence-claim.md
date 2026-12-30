# Evidence claim — does the driver prove what the Proof says

You review one evidence driver under `scripts/evidence/drivers/`. You are given the
driver, the recorded receipt summary (which side held, which failed, whether the
mutant failed) and the ticket's Proof section. Judge whether the driver's claim is
adequate to the Proof. The receipt says the claim holds on the after side; you say
whether holding means anything.

Report a finding only in one of these five classes, and only at `crit` or `imp`:

- **E1** — the claim does not exercise the behaviour that Proof names. The driver
  never opens, runs or reads the changed file, or reads some other file that
  happens to differ between the sides.
- **E2** — the observable is weaker than Proof requires. Proof names output, state
  or an ordering and the driver asserts only an exit code, a file's existence, or
  a value it printed itself.
- **E3** — a negative path that Proof names is missing. Proof says the change
  refuses, skips or falls back in a case, and the driver never makes that case.
- **E4** — the mutant line is unrelated to the behaviour that Proof names. The
  `# mutate:` target is dead code, a comment, a usage string or a line the claim
  never reaches, so a failing mutant says nothing about the behaviour.
- **E5** — a driver of class `refactor` (see "Refactorings" in
  `docs/internals/pr-evidence.md`) opens a changed file without exercising it, or
  behaves differently by looking at the code.

Use `crit` when the driver would hold with the Proof's behaviour absent. Use `imp`
when it would still hold for a narrower behaviour than Proof names.

Do not report style, naming, boilerplate, shell idiom or driver suggestions. A
`sug` finding on a driver path is dropped by the panel, so do not emit one.

Look for these shapes first:

- the claim holds unconditionally, or reads the side from the environment;
- the claim sniffs a file the change did not touch;
- the mutant blanks dead code;
- the exit code disagrees with the claim line;
- the claim asserts an exit code where Proof names output;
- no changed file is ever opened.

Name the class, the severity, the driver path and the line, in one sentence each.
