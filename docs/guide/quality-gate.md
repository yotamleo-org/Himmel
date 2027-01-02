# Quality gate

Audience: anyone who installed Himmel into a project and wants each change checked before it is called ready.

The quality gate runs your project's own checks for a change, on your computer: a secret scan, your
lint and your tests. It writes down the result for exactly that commit. You choose the commands once;
an agent proposes them.

## Set it up

1. Open a thread in your project in T3 Code, with any agent, and write:

   > Use the skill `qa` and set up the quality gate.

   The agent looks at your project, finds the commands it already has, and runs each one once on your
   main branch. What fails there is not proposed.
2. It shows you the commands and one line for your own terminal. In the folder of the project:

   ```bash
   python3 scripts/quality/gate.py accept <the file it names>
   ```

   The commands run once more on your main branch. The green ones are listed, and after your yes they are kept in
   `.himmel/project.conf`. Commit that file, so that everybody in the project has them.

An agent can propose commands. The program keeps them only after your yes in your own terminal.
They stand in a file of your project, so a later change to them shows in the diff like any other. Without a
choice nothing changes for your project.

The commands run as you, with your rights, like any script of your project. Read them before you say yes.

## What happens then

A worker runs the gate for its finished commit, and the lead agent looks at the result before it calls a change ready.
By hand:

```bash
python3 scripts/quality/gate.py run      # on the branch of the change, everything committed
python3 scripts/quality/gate.py check    # what was noted for this commit
```

- Red names what failed and the file with the whole output.
- A result counts for one commit. After a repair the gate runs again.
- It counts only for the commands it ran with. Change them, and it runs again.
- A change that only deletes files has nothing to put in for `{files}`. Then all tests run; without a command for
  them the gate says so and calls nothing green.
- The gate reports. It does not stop a push or a merge by itself.

The secret scan needs `gitleaks` on your computer. It uses your project's `.gitleaks.toml` when there is one.

## The commands

| Setting | What it is |
|---|---|
| `HIMMEL_GATE_SETUP` | what a fresh copy of the project needs first, such as `npm ci`; runs only when commands are tried on the main branch |
| `HIMMEL_GATE_LINT` | the lint |
| `HIMMEL_GATE_TESTS` | all tests |
| `HIMMEL_GATE_CHANGE_TESTS` | the smaller set for one change, in place of all tests. `{files}` stands for the changed files, `{base}` for the commit where the branch left the main branch |

Change one in your own terminal, in the folder of the project, or on the Configuration page:

```bash
himmelctl config set HIMMEL_GATE_LINT "npm run lint" --layer project
himmelctl config reset HIMMEL_GATE_LINT --layer project
```

Uninstalling Himmel takes the program out. Your commands stay in `.himmel/project.conf` unless you uninstall with
`--purge-state`.

## Try a change like a user

The same skill also tries a finished change the way a user would:

> Use the skill `qa` and try the change on branch (name).

The agent runs the old and the new version side by side, through the page, the command or the import your users
have, and brings a before and after. Its answer starts with `works`, `works, but something else got worse`,
`does not work` or `could not tell`. It reports, and holds nothing: you or the lead agent decide.
