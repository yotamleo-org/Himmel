# Code comments and accepted ceilings

## Code comments

Comments that stay (the keep list is poteto's `comment-sicko`, MIT, cursor/plugins
`pstack`):

- license headers;
- behaviour forced by an external dependency, platform or protocol we cannot reshape;
- doc comments that define a public API contract;
- issue or RFC links explaining a constraint the code cannot express;
- lint suppressions, only when the rule is faulty or style-only;

Every other comment goes. A surprise in our own code is a refactor target, not a
comment. History does not belong in code: ticket IDs, review rounds, "CR fix" notes
and judge qids live in git and Jira. A known limitation does not belong in code
either: it is a row in the ceilings ledger (below). A comment that explains a
workaround is a signal to fix the code, or to file one ticket for the workaround. A
decision worth keeping is a short record in the state repo bucket `specs/decisions/`.

### The new-comment gate

`scripts/lint/check-new-comments.sh` refuses a new comment outside the keep list, at
pre-commit (`--staged`) and in CI (`--range <base>`, run from the BASE copies). It
counts, per code file, the comment lines its classifier `scripts/lint/comment-count.awk`
does not keep, and compares the count with the file's row in
`scripts/lint/comment-baseline.tsv` (`key<TAB>count`). The key is the git blob hash of
the path, `printf '%s' <path> | git hash-object --stdin`, so the baseline carries no
file name for a tree-wide name scan to count:

- Only the code files a change touches are judged, so a change that touches no
  commented file can never fail. A touched file's count may not exceed its row; a file
  with no row is allowed none, so a new file starts at zero.
- A touched file's limit is the lower of its row and the count of the base's version of
  the file (the path it was renamed from, for a rename). A sweep that deletes comments
  therefore never has to write the baseline: it lowers the file's limit by itself, and a
  later change that adds one back is refused. The refusal then names the base's count
  instead of the row. The baseline is empty and stays empty.
- The baseline only goes down. A row may not rise above the base's row for that path,
  or for the path the file was renamed from in the same change; a new row above zero
  is refused. CI reads the base's baseline, so a change cannot raise the rows that
  judge it.
- A change that adds no comment always passes: a count or a row above that limit is
  accepted when it is no higher than the count of the base's version of the file, so a
  row that fell behind the tree bills nobody. A change to `comment-count.awk` recounts
  the tree, so for a file that change does not touch the changed classifier takes that
  count; a file it does touch is counted by the classifier the gate runs.
- A merge in progress (`--staged` with `MERGE_HEAD`) is judged against both parents: a
  path's row limit is the higher of the two parents' rows, and a file may keep as many
  comments as either parent's version holds. A count above both parents' is refused.
- Rewording a comment in place, or editing a code line that carries one, leaves the
  count unchanged and passes. The refusal names the file by its path, its count and its
  row, then the added comment lines as `path:line: text`. A raised row whose key matches
  no file at the tip or the base is refused by its key.

What the gate reads: `.sh`, `.bash`, `.zsh`, the `ps1` and `psm1` types, `.py`, `.js`, `.mjs`, `.cjs`,
`.ts`, `.tsx`, `.mts`, `.cts`, `.yml`, `.yaml`, `.css` (`/* */`),
`.awk` (`#`), and a file with no extension that starts with a shebang, read by its
interpreter. In a YAML `run:` block, `#` comments count like shell comments.

What the classifier keeps, because a line-based check can recognise it: the first three
comment lines of a file before its first code line (a one-line purpose and a usage line;
the fourth and later leading lines count like body comments, a blank line inside the
block does not reset the budget, and a shebang, a kept line below or a `/** */` block
does not use it up); a license or copyright line; a lint suppression directive (`shellcheck`, `eslint`,
`stylelint`, `oxlint`, `prettier-ignore`, `biome-ignore`, `@ts-…`, `noqa`, `type: ignore`, `pylint`, `pragma: no cover`, the leak-gate
markers `leak-allow`, `leak-pattern-allow` and `gitleaks:allow`, and the `<name>-ok:`,
`old-term-ok`, `billed-exempt:`, `billed-opt-in:`, `billed-daemon:` and `promoted-ok` markers this repo's own lints read, a fixed list in the classifier); an `http(s)` link; a JS or TS `/** */`
doc block. A license, directive, marker or link is kept only when it opens the comment
text (a link may follow `see`, `ref`, `per`, `from` or `source`): the same words later in
a sentence keep nothing. In an evidence driver (`scripts/evidence/drivers/`), the header
fields `evidence`, `verify`, `mutate`, `not-shown`, `size`, `tools` and `capture` are kept
on any comment line that starts with one of those names, because the evidence tools read them. There is no keep marker.
A comment about behaviour forced by an external dependency, platform or protocol stays by
opening with the link to that constraint.
Detection is line-based, and a shell file's quoting is tracked across lines: a heredoc
body, a Python triple-quoted string and a shell string that spans lines (single or double
quoted, `$'...'`, a command substitution nested inside a double-quoted string) are skipped,
so a `#` heading in a quoted markdown block, a `#` in an embedded awk, jq or sed program and
a `#` in a data row never count. A shell file whose quotes do not balance at its end is
counted line by line instead, so a misread string cannot hide a comment. A `#` inside a JS
template literal that spans lines is not tracked. A changed path git has to
quote (a double quote, backslash or control character in its name), a classifier
that prints no count, or a baseline row whose count is not a plain number of at most
nine digits makes the gate exit 2 (cannot evaluate), as does any lookup or compare
that itself fails. The paths left out are the
whole-file rows of `scripts/lint/ticket-ref-allow.tsv` and its `vendor` rows: verbatim
upstream trees whose comments are upstream's, not ours (the claude-hud fork,
lean-skills, the pstack skills), and fixtures, test data,
archives and generated trees, whose comments are input a test reads or output a tool
wrote. A `vendor` row leaves the new-comment gate only; the ticket-key refusal still
reads the tree. A tree joins by a `vendor` row when `VENDORED.md` records it as copied unchanged
apart from the listed deviations; a tree we modified freely (telegram-himmel,
`scripts/statusline`) does not.

The baseline is empty and stays empty: a sweep lowers each file's limit by itself, so
nothing rewrites rows afterwards. The sweep itself is the `/no-comments` skill
(`.claude/skills/no-comments/SKILL.md`).

To read a baseline diff, hash the paths the change touches and match the keys:

```bash
git diff --name-only origin/main... | while IFS= read -r p; do printf '%s\t%s\n' "$(printf '%s' "$p" | git hash-object --stdin)" "$p"; done
```

The counts by path, highest first. This is a repo-wide look, not the baseline's file set:
it does not leave out the whole-file rows of `scripts/lint/ticket-ref-allow.tsv` as
`--write-baseline` does:

```bash
git ls-files -z --format='./%(path)' '*.sh' '*.bash' '*.zsh' '*.py' '*.js' '*.mjs' '*.cjs' '*.ts' '*.tsx' '*.mts' '*.cts' | xargs -0 awk -f scripts/lint/comment-count.awk -v mode=tree | sort -t "$(printf '\t')" -k2,2nr
```

### Go comment gate

`scripts/lint/check-go-hygiene.sh` judges Go, which the new-comment gate does not read.
It parses each file and refuses a comment that is not a doc comment, a directive
(`//go:`, `//export`, a build tag, a cgo preamble), a licence header or a
`Code generated … DO NOT EDIT.` line before the package clause, a `//nolint` with a linter and a
`// reason`, a `//lint:ignore` or `//lint:file-ignore` with a check and a reason, the
canonical `// import "path"` on the package clause, the closing `Output:` comment of an
`Example` function, or a `Why:`, `Rationale:`, `Evidence:`, `Reason:` or `Invariant:`
block. A comment above an import is not a doc comment. Commented-out code is refused, also
inside a doc comment; indent the code a doc comment shows, as gofmt does.

- It runs in the `lint` job (`--range <base>
  [--tip <ref>]`), through `scripts/ci/lint-changed.sh`; `--staged` is for a run by
  hand. The script and the Go source under `scripts/lint/gohygiene` come from the base
  commit; a base without the gate is a red job.
- Only the `.go` files a change touches are judged. A file may not have more findings
  than its base version, or the path it was renamed from; a new file is allowed none.
  There is no baseline file and no exemption marker. `vendor`, `testdata` and
  `node_modules` trees are not read.
- The same run counts the complexity of each function: 1, and 1 more for each `if`, loop,
  `case`, `&&` and `||`. A new function may have at most 30. An older one above 30 may stay
  as it is, but it may not grow.
- A base version that does not parse allows no findings. `--staged` during a merge judges a
  file only when it differs from both parents, against the parent that holds more findings;
  `--range` always compares with the one base it is given.
- `--staged` for a first commit, with no `HEAD` commit yet, compares with an empty tree.
- A change with no `.go` file passes without a Go toolchain. A changed `.go` file that
  does not parse, or a missing toolchain, exits 2 and names the cause.
- `check-go-hygiene.sh <file.go|dir>...` still judges whole files, for a manual look.

### The edit-time check

`scripts/hooks/block-new-comment-edit.sh` runs the same gate before an Edit, Write or
MultiEdit lands, so an added comment is refused when it is typed, not at the commit.
It builds the post-edit content of the file, then runs
`bash scripts/lint/check-new-comments.sh --proposed <path> <content-file>` in the edited
file's own repo and denies on exit 1. The hook counts nothing itself, so it cannot
disagree with the pre-commit gate: both read the same classifier, the same keep list and
the same limit (the lower of the baseline row and the base's count).

- A file already over its limit passes an edit that adds no comment.
- To move a comment, delete it first, or make the move one MultiEdit; an insert before
  the delete is refused.
- It judges only the paths `--code-re` selects (that includes every file with no
  extension; the classifier then counts only one with a shebang), a path through a
  symlinked directory by its physical path, and never a `file_path` that is itself a
  symlink.
- It runs a repository's own gate script only for a file in the session's own repository
  (a work tree listed by `git worktree list` in `CLAUDE_PROJECT_DIR`), so an edit in a repository the
  session did not start in never executes that repository's code.
- It fails open: no `jq` or `node`, an edit whose `old_string` does not match, a gate copy
  without `--code-re`, or `--proposed` exiting 2 passes the call, and the pre-commit gate
  still judges the commit.
- Bypass: `NEW_COMMENT_EDIT_OK=1 claude`, set in the launching shell.

It runs on the native Claude lane. Codex and Antigravity edit through `apply_patch` and
`edit_file`, which the hook does not read yet; their lane-parity cells are
`gap-ticketed`, and the pre-commit gate is their check.

### The history-comment gate

`scripts/lint/check-history-comments.sh` enforces this at pre-commit (`--staged`)
and in CI (`--range <base>`, run from the BASE copies). It reads one classifier,
`scripts/lint/ticket-refs.awk`, and one rule list,
`scripts/lint/ticket-ref-allow.tsv`, which owns the ticket-key pattern in its `key`
row. An added line carrying a key in any tracked text file (code, comments, output,
Markdown, YAML, JSON, TSV) is refused unless a row of the list covers it. The
only other rows are K6, data a program reads (one row per file and line shape, found by
tracing which program parses the key), and `vendor` rows, which leave the comment gate
only. Fixtures, mirror copies, changelogs, release and migration docs, archives and
the list itself carry no key row: a key there is refused like any other. A key a program reads needs a K6 row, landed in its own change before the
change that needs it, because CI judges a PR with the base list. In a test file a
key is data (K5), refused only on a whole-line comment and in four citation shapes:
keys in parentheses right before a closing quote, `SKIP` or `FAIL` followed by a
key, a quoted message that opens with a key and a colon, and a trailing comment
outside every quote. The escape for a test that asserts product text carrying a key
is a key built at runtime.

**History wording** is refused in an added comment, whole-line or trailing, of a
code or YAML file (test files included): review rounds, "CR fix" notes, judge
qids, PR numbers (`PR #9`, or two digits or more), issue numbers (`#42`; a lone
`#1` is an ordinal), an ISO date framed as history (opening the comment, in
parentheses, or after "on", "since", "as of", "until", "before", "after",
"ruling" or "ruled"), "used to", "formerly", "previously", "was renamed / moved /
removed / replaced", "operator ruling" and a framed incident. "No longer" is not
refused: it mostly describes present behaviour. Block-comment continuation lines
and docstrings are not read, a trailing `#` directly followed by a digit is data, and a `#` line added to a YAML block scalar is read
as a comment.

**Release numbers.** An added line of a code or YAML file, comment or code, may not
name a release of Himmel with its `v`: read `VERSION`, or name the thing rather
than the release. The series is told from the `VERSION` file, not from git tags:
the current major up to the next minor (prereleases included), plus the 0.1 to
0.3 releases. Test files, `vendor` trees, `unversioned` rows (evidence drivers and
the site sidebar), Markdown, JSON and other non-code files pass, as do action pin
tags after `@<sha>` and the `rev:` lines of a pre-commit config. The accepted limits: a third-party
version that falls inside that series is refused unless it has one of those pin
shapes (write it without the `v`), a release of an earlier major after the first is
not recognised, and a repository without a `VERSION` file has no such rule.

Binary files are
skipped by content; there is no `history-ok` or `ticket-ok` exemption. Detection is
line-based, not a language parser: split calls and strings on continuation lines
are not tracked. Existing unchanged lines are not touched; the removal of the keys
already in the tree is a separate piece of work, checked by hand with
`scripts/one-shot/check-ticket-refs.sh`, which is never wired into a hook, a suite
or CI. A missing or unreadable classifier or rule list makes the gate exit 2 (cannot
evaluate), at pre-commit and in CI.

### The strict ticket-key lint

`scripts/lint/check-new-ticket-ids.sh` is the rule the history-comment gate cannot be:
a change that adds a ticket key to any tracked file, or adds a file name that carries
one, is refused, with no allow list (a test file, a fixture, a changelog and a data file
are judged like any other text). It judges added lines only and skips binary files.
Run it by hand with `--staged` (the index against HEAD) or `--range <base> [--tip <ref>]`;
it exits 0 clean, 1 on findings, 2 when it cannot evaluate. The `lint` job of `pr.yml` runs it through
`scripts/ci/lint-changed.sh`, lint `new-ticket-ids` (`--range <base>`, run from the BASE copy;
a missing base sha or base copy is a red job). Its suite is
`scripts/lint/test-check-new-ticket-ids.sh`.

## Ceilings

A ceiling is a known, deliberate limit of the code: what it does not do or
guarantee, and the condition that would justify lifting it. It used to be written
next to the code as a ponytail marker. It now lives in one private ledger per
state bucket, `<bucket>/specs/ledgers/ceilings.tsv`, so the code carries no
limitation notes and review still sees them.

- **Writing a row.** `scripts/ledger/ceiling-add.sh add --file <path> --anchor
  <name> --ceiling <text> --trigger <text> [--ticket <key>]` appends an open row
  and prints its id (`C-0001`, …). The anchor is a function, case label, variable
  or JSON key in that file, never a line number. `set --id <id> --state
  lifted|obsolete|dropped --note <why>` closes a row by appending a new one; the
  ledger is never rewritten. `import --check` and `import --pr <n>` load a draft
  of many rows at once.
- **Reading it in review.** `/pr-check` prints a `CEILINGS:` header on stderr with
  the open rows for the files a diff touches, and the judge agents and the API
  judge read the same lookup, `scripts/ledger/ceiling-lookup.sh --range
  <base>...<head>`. Row text is shown only in a Claude session. A verified Codex or
  Antigravity session, or a verified non-Claude T3 provider session, gets each row's id, file, anchor and ticket, the `--ids` lines;
  any other session sees `CEILINGS: withheld`. A verdict record carries row ids only.
- **Citing a row.** A review finding that restates an open row at its anchor is
  answered with the row id. A ceiling never excuses a defect the change
  introduces, and a row that no longer matches the code is itself a finding.
  Row text never goes into a GitHub reply, a PR body or a verdict reason.
- **Keeping it fresh.** The himmel-update gap audit lists open rows whose ticket
  is Done, whose file is gone or whose anchor no longer matches.
- **The gate.** `check-history-comments.sh` refuses an added ponytail marker (the
  word and a colon, any case) in any tracked text file outside a whole-file row
  of the rule list; a deleted marker line is never refused. The refusal says to
  record the ceiling with `ceiling-add.sh add`, then delete the marker.
