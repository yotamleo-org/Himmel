# You change this, so look there too

For whoever builds a change to Himmel, and for its reader and judge. Most changes that turned main red were right in
themselves. They had forgotten a place that copies, counts or lists the thing that changed.

Find your kind of change, put your own words into the command and run it **before you hand in**. Read the hits; most
need nothing. No program checks that you did.

Before the reviews, run `bash scripts/ci/before-reviews.sh --title-file <file> --body-file <file>` with
`HIMMEL_REPO` set to your main checkout. It writes all generated pages and lists again, in a commit of its own, and says
in about a minute what is missing in the title and the text, the before and after too. Add `--recording <folder>` when
`before-after run` has recorded this version. A new commit by this command makes an older recording too old, so run it
once before you record.

In the commands, `TESTS` stands for `'*/test-*' '*.test.*' scripts/evidence/drivers`.

| You change | Look there too | Command that finds them | It happened in |
|---|---|---|---|
| **A default**, such as the default model | Tests and proof scripts that write the old value down; the model lists `scripts/lanes/lanes.json` and `scripts/models/supported-models.json`; the pages that name it | `git grep -lF '<old value>' -- TESTS scripts/lanes scripts/models docs` | #9804: two proof scripts still expected the old model |
| **A count**: you add or remove a row of a data file | The test that knows the number of rows | `git grep -nwF '<old number>' -- '<folder of its test>'` | #9199: a test still wanted 189 questions, there were 188 |
| **A list** of exceptions or allowed things | Tests with an example for the entry you take out | `git grep -lF '<a plain part of the entry>' -- TESTS` | #9429: a test still used a folder the secret scan no longer leaves out |
| **The place of a file**, or a program reads one more file | Tests that build a small copy of Himmel. They name or copy the program that reads the file, not the file | `git grep -lF '<program that reads it>' -- TESTS` and `git grep -lE 'cp -[rR].*<folder of that program>' -- TESTS` | #9693: the merge test did not copy the reviewer list to its new folder |
| **A folder that programs are called from** | The lists that decide which tests start | `git grep -nF '<folder>' -- 'scripts/ci/*.txt' 'scripts/ci/*.tsv'` | #9397: the ticket tool used a new folder, and its tests did not start for it |
| **A command, skill or page goes away** | `scripts/models/wording-sites.json`, the questions in `scripts/eval/routing/cases/`, the catalogs | `git grep -lF '<its name>'` | #8751: the list of model sentences still named the deleted page |
| **A sentence on a docs page** | Tests and lists that hold the sentence word for word | `git grep -lF '<file name of the page>' -- TESTS scripts/models` | #9235: a test held three rows of the model table in their old form |
| **A command page** in `.claude/commands/` | Its copy in `.agents/skills/`. Some copies are made by a program, some by hand | `node scripts/agents-md/skills.mjs --check` and `git grep -lF '<name>' -- .agents/skills` | #9285: the copy was not made again |
| **A page in the menu of the docs website** | `site/astro.config.mjs`, `site/allowlist.txt`, and the menu the website's test expects | `git grep -nF -e '<title of the page above it>' -e '<its path>' -- site scripts/docs-site` | #9740: the website could not be published until the third place knew the page |
| **A program loads one more file**, or you add a file beside others that are listed one by one | The lists that name its neighbours, such as `scripts/lib/review-paths.tsv` | `git grep -lF '<path of a neighbour>' -- scripts` | #9208: the state feed began to load a file that two lists of guarded paths did not name |
| **A program now names another one**, also in a comment or a baseline file | Tests that list who may name it | `git grep -lF -e '<the name>' -e '<your program>' -- TESTS` | #9171: two tests allow only a few files to name the state store |
| **Lines move**, because you add or remove some above | Places that cite `file:line` | `git grep -nF '<file name>:'` | #9222: a stored answer pointed two lines too high |
| **The text of a program or a test** | Tests that search in that text | `git grep -lF '<file name>' -- TESTS` | #8994: the package test looked for a line that was now written differently |
| **What an installer or uninstaller step does** | The tests of the other installers and uninstallers that run the same step | `git grep -lF '<the script>' -- 'scripts/install/test-*' 'scripts/machine-setup/test-*' 'scripts/test-*' scripts/lib/tests`. A hit in a `testlib-` file stands for every test that loads it | #9241: one of the tests that start the plugin installer did not set the new switch |
| **What a user can see, type or expect**: the installer, the uninstaller, the update, the list of checks, the session notes, the code review, a setting, a screen | The pages that describe it or used to change together with it. Read each one and repair what is no longer true | `python3 -I scripts/docs/pages-for-change.py origin/main`, after your commit. The small checks (`scripts/ci/lint-changed.sh`) print the same. It names about half of the pages that go wrong, so search for the thing you changed too | #9714: Antigravity got its checks, and the first steps and troubleshooting pages still named only Claude Code and Codex |
| **A new GitHub workflow** | The pinned CI image, which must be the same everywhere; `scripts/ci/workflow-red-list.txt` | `git grep -nF 'himmel-ci@sha256' -- .github` | #9318: the new workflow came with an older image |

## When you find a place

Repair it in the same change. Where a test copies a value, it is better to let the test read the value from its one
source than to write the new one down.

## When you write or change a test

Most tests that fail once and pass again ask the clock or share a file. Ask two questions of each row:

- **Which event does this row wait for?** A file, a line of output, the end of a process. "It is surely done after two
  seconds" is no event: on a busy machine it is not. Where speed is the subject, the row gets a shell test of its own
  with the tier `daily` in `scripts/ci/suite-tiers.tsv`.
- **Who else writes this file?** Another test that runs at the same time, a program the test left running, or the home
  of the user. Give each test its own folder, and wait for the end of what it started.

## Before you build a new check

Write down two things: what it costs in seconds on a normal pull request, and a real fault it would have caught. Without
both it is not built.

## A new row

Add one when a change has turned main red, or has reached a user broken, in a way no row names. A row needs a real case
and a command that finds the place of that case. Without them it stays out.
