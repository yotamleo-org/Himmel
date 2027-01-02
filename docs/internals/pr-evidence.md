# PR evidence recordings

A behaviour PR shows what it changes with a Before | After recording of one committed driver, and the recording is tied to the proof the ticket owes. The Before side runs the driver at the PR base, the After side at the PR head. Both sides run the same driver bytes. A merged PR can be re-recorded at its merge commit to close the owed proof.

## Before and after on a pull request

The separate, public tool [before-after](https://github.com/yotamleo-org/before-after) runs one command on the old and on the new version and puts the two results side by side on the pull request: pictures, a video, or what the command printed. It carries the proof of a page and of code. What counts as proof, and who judges it, stays here: [the table of proofs](../handover/worker-sections/shell-and-tests.md#tests). The recorder described below is the older way.

Get it once: clone the repository and run `npm link` in the clone, or start `node <clone>/bin/before-after.mjs` in place of `before-after`. Its README lists the programs it needs.

Commit first, then record, then attach once the pull request is open. A new commit needs a new recording. The check `before-after` is red until the text holds a recording of the newest commit, and neither the merge service nor an agent merges a change with a red check. It asks for one when a change touches a page or code; the list of paths stands in `.github/workflows/before-after.yml`.

**A page.** A ready command takes pictures of the web pages you name, wide and on a phone, with made-up data:

```bash
before-after run --on instabox --with scripts/config-ui/tests/e2e -- \
  "bash scripts/config-ui/tests/e2e/record-pages.sh config 'status?view=workflow'"
before-after attach --pr <number>
```

`fleet` and `'fleet?tab=trends'` name the Fleet page, and `plain:` before a name (`plain:health`) shows the page as an install without the operator's view sees it. A change that shows only after a click needs a script of its own; the tool's example is a start. Look at the pictures before you attach them: they must show the change.

**Code.** The command is the one test that fails before the change and passes after it. `--with` lays the new test over the old version, `--git` gives the copy a repository:

```bash
before-after run --on instabox --git --with <test file> -- "bash <test file>"
```

The pull request then says "The command failed before and passes after". Read the old side: it must fail for the reason you expect. One command of a few minutes, no long suite; the output becomes part of the pull request's text, so keep it short.

**Limits**

- `--on instabox` sends the committed code to a rented machine. An unpublished change to a guard or a trust file (`scripts/ci/ci-trust-paths.txt`) never goes there: record it after the push, or on a computer of your own with `--on local`.
- No scan finds a key inside a picture. Record made-up data only, never a page of your own installation.
- No before and after makes sense? The pull request says so in one line: `Before/after: not needed, because <reason>`.

## Invocation

Run every entry point from the primary checkout, so the toolchain is the reviewed one from `main`:

```bash
bash <primary checkout>/scripts/evidence/<entry>
```

For the `.mjs` entries (`secret-scan.mjs`, `render.mjs`, `compose.mjs`) the same path runs under Node: `node <primary checkout>/scripts/evidence/<entry>`.

Each entry point compares its toolchain files with `refs/remotes/origin/main` and refuses with `EVIDENCE-REFUSED toolchain-not-main <path>` on a difference. A PR that edits a toolchain file therefore records with the `main` copy, while its own driver code still runs inside the sandbox.

## The commands, in order

| Order | Entry | Job |
|---|---|---|
| 1 | `secret-scan.mjs` | Key and identity scanner. `--driver <file>` also checks a driver's headers and refuses paths to secret stores. |
| 2 | `record.sh` | Records one side (Before or After) of a driver and refuses any claim that does not end the way its side requires. |
| 3 | `render.mjs` | Renders the gated visible text into stills, an MP4 and a transcript. |
| 4 | `compose.mjs` | Builds the bundle and its `manifest.json`, and verifies a bundle. The bundle holds `before-after.mp4`, the two recordings side by side, labelled BEFORE and AFTER; the shorter one is held on its last frame. |
| 5 | `gate.sh` | The publish gate. Scans every byte about to be published, five ways, and fails closed. |
| 6 | `publish.sh` | Uploads the gated bundle to the evidence host and posts one comment on the PR. When `gh pr comment --attach` is available it also uploads `before-after.mp4` as a GitHub attachment and puts that URL in the comment, so the video plays in the comment; otherwise the comment links the release copy. |
| 7 | `prove.sh` | After merge, re-records at the merge commit and writes the proof artifact the proof ledger accepts. |
| - | `required.sh` | Decides from the changed paths whether a PR needs a proof, and whether a PR comment holds a recording. Read by ready-check check 25 and by the upload check. |
| - | `verify.py` | The one verifier. Prepublish, the rehearsal and ready-check check 26 all call it, so one driver gets one verdict. See [The unified verifier](#the-unified-verifier). |

The pilot driver is `scripts/evidence/drivers/himmel/12408.sh`. It exercises `required.sh decide` and `match` on fixture files.

## The driver contract

A driver is one bash file at `scripts/evidence/drivers/<project>/<number>.sh`, committed in the PR. It carries header lines:

- `# evidence: <one line>`, the claim, exactly once.
- `# not-shown: <one line>`, one per path the driver does not exercise, at least one.
- `# size: <cols>x<rows>`, optional, default `160x45`, at most `200x60`.

A driver must not ask the station's key store when somebody runs it directly. One that starts the config page puts `NODE_ENV: "test"` in the server's environment. Any other driver that needs it writes the line `export HIMMEL_SECRETS_KEYRING=off`, the only line that names a key store and passes the driver scan. `scripts/evidence/test-driver-key-store.sh` counts the calls of every driver that uses the config page's code.

The last non-empty output line is `EVIDENCE-CLAIM holds` with exit 0, or `EVIDENCE-CLAIM fails: <reason>` with exit 1. In a PR the Before side must fail and the After side must hold; for class `refactor` both must hold (see [Refactorings](#refactorings)). In proof mode the After side must hold. Anything else is refused as `claim-mismatch`, so a sandbox setup error never counts as a Before failure. The refusal is followed by `record: claim line read: <the last line>`, taken from the scanned and cleaned transcript; `record-on-boat.sh` passes both lines on.

Output is line-oriented UTF-8 text. Only LF, CR, BS, TAB, colour (SGR) and erase-in-line escapes are allowed. A driver never prints a key-shaped string, not even a fake one.

A driver prints no web address, long path or generated name; it prints a short fixed word for it, such as `W` for its temporary folder. The publish scan refuses a run of 24 or more mixed characters without a space. In the script's own text it also refuses a name ending in `KEY`, `TOKEN`, `SECRET` or `PASSWORD` whose value runs to 8 or more characters, counting text behind it: give it a line of its own with a short quoted value, such as `NAME="abc"`. It refuses a path with `/home/`, `.himmel` or `.env` in it too, also under a made-up home. Before asking for a recording, scan both with `node <primary checkout>/scripts/evidence/secret-scan.mjs`: `--driver <script>` for the script, `--raw <saved output>` for its output.

## Record modes

- **Sandboxed (default).** The driver runs under `/usr/bin/bwrap` (else `/bin/bwrap`, never found through `PATH`): no network, an empty home, no real home, no `/run`, no `.git`, and a clean environment. A checkout or git directory outside the masked trees is masked too. The checkout is a plain `git archive` tree. This is the only mode whose bundles can be published.
- **`--no-sandbox` (test fixtures only).** Accepted only together with `--test-gh`, which limits it to a fixture repository and a `TEST-` ticket. The driver runs on the host with a private scratch `TMPDIR`, which does not stop it reading the real home or changing host files. The bundle is stamped `unsandboxed`, and `compose.mjs verify`, `publish.sh` and `prove.sh` refuse it.

Mode `pr` records Before and After. Mode `proof` records the After side only, at the merge commit.

### On a rented test machine

Recordings can be made on a rented test machine, and the evidence names it. Save the pull request's data where `gh` works, and copy the file to the machine:

```bash
gh pr view <N> --repo <owner/name> --json number,url,state,isCrossRepository,baseRefOid,headRefOid,mergeCommit,title > pr.json
record.sh --mode pr ... --pr <N> --slug <owner/name> --pr-data pr.json
```

`--pr-data` works in mode `pr` only, with the sandbox, and the recorder then calls no `gh`. It accepts only a file for the named pull request (`pr-metadata-unavailable` otherwise), and only on a supported rented machine (`machine-not-rented` otherwise). Both sides must be recorded this way, from the same file, or `compose.mjs build` refuses with `stamp-mismatch`. The comment names the machine, and `publish.sh` also requires the pull request's base on GitHub to match the recorded one (`stale-base`).

Recordings can also be made on a second kind of rented test machine, and the evidence names it. One script, run where `gh` works, does both sides and, when the driver has a `# mutate:` line, the planted fault:

```bash
record-on-boat.sh --ticket <KEY> --pr <N> --slug <owner/name> --out <dir> [--pin-ref <ref>] [--place boat|instabox]
compose.mjs build ... --before <dir>/before --after <dir>/after --boat-record <dir>/boat.json [--mutant <dir>/mutant]
```

Before the script rents a machine, it asks `boat-pool.sh scan`, the secret scan of every other rented run, about the folder it sends, the command and, for a recording with a pin, the commits that are not on `main`. A finding, or a scan that could not run, ends the recording as `scan-refused`, and nothing is sent.

The machine keeps a record of the one command it ran, and `build` accepts such a recording only with that record and only when it fits both sides (`boat-unproven` otherwise). The script deletes the machine only after the record and the fetched files agree; otherwise it names the machine, which ends on its own, and the record with it. On Boat the command may take 20 minutes, enough for three sides of five minutes; Boat's record then gets its end up to half a minute late, so the script asks for a minute. InstaBox allows ten minutes.

Before the first side the same command puts Node and Bun on the machine, in the versions and with the checksums that `scripts/vm/ci-runner/check25-tools.sh` names at the `main` commit of the recording. The recorder runs with these, and so does the driver, on every side. It stops before any side with `tool-download`, `tool-checksum`, `tool-unpack`, `tool-version` or `tool-install` and the tool's name; pins that cannot be read refuse as `tool-pin-unreadable`. The bundle's `manifest.json` names both versions under `boat.tools`, or `instabox.tools` for a recording made on InstaBox. A driver that uses `node` needs no `# tools:` line. One that uses `bun` must name it: without the line it gets the machine's own `bun` or none. `npm` and `npx` stay the machine's own.

The set-up also installs `gitleaks` and `shfmt`, each checked by its sha256. The `shfmt` version and sum are the ones `.github/ci-image/Dockerfile` names; a pin that cannot be read refuses as `tool-pin-unreadable shfmt`.

The second kind is Boat or InstaBox: `--place` names it, else the first of the two in the user's setting is taken, and Boat when nothing is set. On InstaBox the machine starts without vault or stored secrets, and the money rule is the test pool's ([which service the pool rents](../setup/vms.md#which-service-the-pool-rents)): without `maxCredit` on the `instabox` entry only the plan's allowance is used, and the refusal names that setting. A start with a price is refused, and every start while overage is unpaid; the check and the start hold the lock of the pool's own starts, so no other start of this computer comes between them (one of another computer still can, as that page says); setup installs `bubblewrap` and `ffmpeg`. When the included starts are used up, the refusal `no-sandbox-available` follows a line that says so and when new ones come; if InstaBox refuses the start itself and its usage then shows no full window or cannot be read, the reason and the time come from that refusal. The recorder does not go on to Boat. The published `manifest.json` keeps the run's times and the machine's template; of the service's machine and command ids it keeps the sha256, and the ids themselves stay in the local `boat.json`.

Go is set up only when the changed files hold Go or lie under `core/` or `controlplane/`, or when the driver's own text runs it. The version is the highest that a `go.mod` of the base or the head names, with `GOTOOLCHAIN=local`, and the modules of both are loaded before the network is cut. It is unpacked to `/usr/local/go`, after the Go that the machine's image brings is removed. The download's sum comes from go.dev in the same run and is not pinned in the repository.

With `--mutant <dir>`, `build` puts the planted fault's result on the comment (`mutant-mismatch` when it is not this driver's, this head's and a failing claim). Without it the comment says that no planted fault was tried. Of a refactoring's several `# mutate:` lines the machine tries the first, and `build` takes only that one; the final check tries each.

## Verify mode

`record.sh --mode verify` re-runs one side of a driver and records nothing for publishing. It makes no `gh` read, renders no media and always runs sandboxed.

```bash
record.sh --mode verify --ticket <KEY> --side before|after|mutant --ref <sha> --driver-ref <sha> \
    --expect holds|fails --out <dir> [--base <sha> --mutate <path>::<text>[::+k] or <path>:<line>] [--pin-ref <ref>]
```

| Exit | Meaning |
|---|---|
| 0 | The claim and the exit code match `--expect`. |
| 1 | `claim-mismatch`: the last line is a claim that differs from `--expect`. |
| 2 | Everything else, with one `EVIDENCE-REFUSED <word>` line: `no-claim`, `timeout`, `output-cap`, `trace-unavailable`, `mutate-invalid`, a secret finding or a setup refusal. A claim that matches `--expect` with the wrong exit code is `exit-mismatch`. |

- **Mutant.** `--side mutant` blanks one line of the tree at `--ref`, then checks the file's syntax where its type has a rule. The line must be in a new-side hunk against `--base` (any line of an added or renamed file; any line of a modified file when the PR adds nothing to runtime files) and must not be blank or a bare block keyword. `.sh`, `.py`, `.mjs`, `.js`, `.cjs`, `.ts`, `.tsx`, `.jsx`, `.json` and `.go` are syntax-checked (`.go` with `gofmt -e`; with no `gofmt` the side refuses `tool-missing gofmt`, while the target check says the file was not parse-checked there and accepts it; it only parses, so a Go driver builds the package first and ends as a set-up error when it does not compile); `.css` and `.html` take no check, because their parsers skip a bad line; `.tsv` takes none either (a `#` comment line in a `.tsv` is refused); any other type cannot be mutated. A red mutant run whose output holds a shell `unbound variable`, `command not found` or `syntax error` diagnostic (dash words these `not found`, `parameter not set` and `Syntax error`), or a `NameError`, `UnboundLocalError` or `ReferenceError`, is refused as `mutant-crashed`, naming the line: the script broke off and no check noticed. It reads the driver's own output, so a driver that hides the error output is not caught. A `# mutate-with: <text>` line directly under a `# mutate:` line puts that text, at the old indentation, in place of the blanked line; the recorder prints it as `EVIDENCE-MUTANT`.
- **Mutate target.** `# mutate:` names the line in one of two forms. The text form `<path>::<text>` is the one line of `<path>` that contains `<text>` as a plain substring (never a pattern); `<text>` may hold `,`, `:` and `::`, and no tab. `<path>::<text>::+k` is the `k`th line after that line, `k` from 1 to 30; a trailing `::+<digits>` is always an offset, so `<path>::+5` (empty text) and `::+0`, `::+07`, `::+31` are refused. The line form `<path>:<n>` is a line number. The text must be on exactly one line: no match, more than one, or an offset past the end of the file refuses as `mutate-invalid`, and nothing falls back to a number or to the first match. A text target survives any edit that leaves its text and the lines up to its offset alone; an offset target still moves when a line is added or removed between its anchor and its target, so pick another target line whose own text is unique. `scripts/evidence/mutate-resolve.awk` is the one resolver of a value to a line number (`parse_mutate` in `verify.py` must stay in step with it through the shared fixture table), `scripts/evidence/fixtures/mutate-grammar.tsv` holds the shared test table, and `scripts/evidence/test-mutate-targets.sh` checks drivers' targets against the tree; [Re-verifying merged drivers](#re-verifying-merged-drivers) says which. Until the cutoff commit lands, a line-form value on a driver the PR adds or edits passes with a `WARN mutate-line-form-deprecated` line on stderr; a PR whose base already holds the cutoff commit gets `mutate-invalid` for it. `/pr-check` runs the target check for any PR that edits a driver or a file a driver targets.
- **Guest driver.** The recorder reads the original header, then replaces each `# mutate:` line in the guest driver with `#` to preserve line numbers. It passes no side variable. `secret-scan.mjs --driver` reports `side-read <file>:<line>` for any literal mention of `EVIDENCE_SIDE`. A driver should check the behavior of the code it runs.
- **Trace.** `<out>/opened.txt` lists the tree files the driver opened, one path per line. `opened-trace.py` records them with inotify; an overflow, a failed watch, or a driver that renames a directory holding tree files, or puts anything (a directory, a symlink or a file) at its path, refuses `trace-unavailable` and writes no list.
- **`side.json`** carries `"mode": "verify"` and `opened_sha256`, so `compose.mjs build` refuses it.

Two helpers share the entry point. `record.sh --print-header <driver>` prints the `verify`, `mutate`, `tools` and `capture` header lines as `key<TAB>value`, and refuses a repeated or out-of-header one; a driver of class `refactor` may repeat `# mutate:`, each with another target. `record.sh --probe <file>` prints the video size of a file, read by `ffprobe` inside the sandbox.

A driver that needs `bun` names it on a `# tools: bun` header line. The recorder then binds the host binary read-only at `/run/tools/bin`. Any other name, `playwright` included for now, refuses `tool-missing`.

## Refactorings

A refactoring changes the code and nothing that anyone can see. A driver with `# verify: refactor` holds on the base and on the head with the same output, and fails with each of its mutants. The builder declares the class in the driver; no option or variable sets it. The recording and the publishing refuse the class with `title-mismatch` under a `fix` or `feat` PR title. Main's floors stay: an added code file is opened by After, a change that only deletes opens deleted code on Before, and After opens at least one changed runtime file.

The driver's duties:

- **It cannot ask which side it is on.** Both checkouts contain the same driver with its mutation headers blanked. Every file has one fixed modification time, including on the mutant side.
- **It opens every changed runtime file**, on Before each one that exists on the base, on After each one that exists on the head. A settings or data file (`.json`, `.jsonc`, `.yml`, `.yaml`, `.toml`, `.tsv`, `.csv`, `.ini`, `.cfg`, `.conf`) may stay unopened when its full path is the first word after `# not-shown: `, on a line of printable ASCII characters, and no `# evidence:` or `# not-shown:` line of the driver holds a `<`. So the PR comment shows the name. Code is never exempt.
- **It has a `# mutate:` line for every changed code file with new code lines** (`.sh`, `.py`, `.mjs`, `.cjs`, `.js`, `.ts`, `.tsx`, `.jsx`; blank lines, comments, bare block keywords and `.d.ts` files do not count; in JavaScript and TypeScript a `/* */` comment below the file's first backtick counts as code), and fails with each. An empty `# mutate:` line is refused as `header-invalid`. Several `# mutate:` lines are allowed for this class only. A deletions-only change takes none. The target must be a line that can be blanked without a syntax error: if there is no other, set the changed condition into a variable on a line of its own and test the variable. An `if` with only the condition moved to its own line does not work in shell and JavaScript.

No machine check proves that behaviour is unchanged. So a change whose driver says `# verify: refactor` always gets a judge, also off the trust list, and `go.sh` gives no GO for a refactoring without a judge's GO at that head. **The judge's duty**, for a driver of class `refactor`, is to read three things. Each point that fails is a NO-GO.

- **The diff:** no visible change of behaviour, no changed or dropped expectation in an existing test, and no file on `# not-shown:` that does change something. Read each removed line of a code file that has no mutant: the machine asks nothing about it.
- **The driver:** it runs each changed code file that needs a mutant and does not only read it, and it does not branch on the text or the times of the files in the checkout. The machine stops neither.
- **The title:** at the head that merges it is still not `fix` or `feat`. After the publishing the machine only warns.

## The unified verifier

`scripts/evidence/verify.py` runs as `python3 -I` from the repository under test, with `--anchor` naming the trusted checkout. It reads the title keys, the merge base and a `git diff --name-status -M -z` file, then prints one line per key: `evidence <KEY> pass|fail|unread|skip|not-required <receipt|-> <reason>`. Exit 0 is pass or not-required, 1 fail, 3 unread, 4 skip, 2 usage.

| Profile | Caller | Reuse |
|---|---|---|
| `collect`, `prepublish` | by hand | A signed receipt and a signed Before cache are reused. |
| `rehearsal` | `verify-pr-evidence.sh` | Never. It runs every side. |
| `ready` | `check26.sh` | A signed pass receipt is spot-checked: Before plus one other side (After1 for `refactor`, with both outputs compared; After1 alone for `data`), uncached. A mismatch runs every side and adds `receipt-mismatch`. |

- **Policy.** A driver the PR touches needs `# verify:` and, for `fix`, `feature` and `refactor`, `# mutate:`, named by text (see Mutate target; the line form warns). A deletions-only refactor takes no mutate line. A driver the PR does not touch keeps its class, only a missing class counts as `fix`, and it runs a mutant only if it has a mutate line. `verify.py --explain-policy --class <c> --touched yes|no --headers <list>` prints the verdict and reads no git.
- **Receipts.** `<git-common-dir>/evidence/receipts/<sha256>.json`, keyed by head, driver blob and merge-base tree, signed with the `go-gate.sh` message MAC. A missing key or a bad MAC means no reuse.
- **Refusal words.** One table maps every `EVIDENCE-REFUSED` word to fail or unread. An unlisted word is `fail unknown-<word>`.
- **Platforms.** Linux runs the sides in bwrap. Darwin runs them under `sandbox-exec` only when `scripts/evidence/macos-sandbox.sb` exists, otherwise the key is `skip no-sandbox`. A side with `platform: darwin` and `trace: deferred-linux` may omit `opened.txt`; such a receipt is never spot-checked.
- `verify.py --decide` prints the evidence decision, `--replay` re-judges a stored receipt, and `--gate-mode` prints the Check 26 mode.

## Toolchain pin

The toolchain is `secret-scan.mjs`, `gate.sh`, `record.sh`, `render.mjs`, `compose.mjs`, `publish.sh`, `prove.sh` and, for `record.sh`, `opened-trace.py` and `mutate-resolve.awk`, plus the redaction and gitleaks helpers and `.gitleaks.toml`. The stamp in each bundle names the `main` commit that ran. A test-only pin is stamped as test and is refused for a real publish.

One run uses one `main` commit, fixed by the Before side. Give the After side that commit with `--main-commit <sha>` (the 40 hex after `main@` in the Before side's `side.json`). The commit must be on `origin/main`, and the recorder files must be the same there, at the `main` tip and on disk. `compose.mjs` then builds although `main` has moved on. Halves that name different commits are refused, and so is a `--boat-record` whose command ran at another commit than the halves name.

## Leak layers

No API key, token, credential or private identity may reach the evidence host, a PR comment or a terminal. Seven layers enforce this, and each fails closed:

| Layer | Stops |
|---|---|
| Toolchain pin | A PR loosening its own scanner or gate and publishing under the loosened rules |
| Sandbox | The driver reaching a secret |
| Static driver check | A driver naming a secret store |
| Raw output refusal | Key-shaped output reaching render |
| Render scrub | Fixed sandbox paths and nonces only |
| Publish gate | Every published byte and the text behind every pixel |
| Clean publish | A caller variable steering the publish-time gate |

No layer prints a matched value. A finding is a class and a file (and line), never the value.

## Host and operator prerequisite

The host is the public repository `yotamleo-org/himmel-evidence`, one prerelease per bundle. Everything it holds is public. Before the first live publish, confirm that the station `gh` token has upload access to it.

Use the directory printed by `compose.mjs build`. The default directory and release tag share a 12-character fingerprint of the ticket, repository, PR number, base and head. A replacement PR for the same commit gets its own bundle. Retrying the same comparison selects the same location. Publishing still refuses to replace assets whose bytes differ.

Earlier bundles used the first 12 characters of the head commit. Use their original paths and receipts for verification. The full commit IDs remain in each manifest.

## Proof binding

`prove.sh` writes no ledger row. It checks `published.json` against `manifest.json` and the final comment body, re-records the After side at the merge commit on `origin/main`, and writes a proof artifact that says `VERDICT CLOSE` only when that run holds. The existing proof validator and the `owe.sh close` path accept the artifact unchanged. It is cited in the decision JSON as a proof artifact path under `~/.himmel/state/evidence/<KEY>/`.

## Rules in `required.sh`

`required.sh decide` reads the changed paths alone, both names of a rename: a PR that changes only docs, tests or chore files needs no proof, every other PR does. No line in a ticket changes that, and there are no classes to opt out with.

The proof stands in the PR body under `## Proof`: before and after, or one sentence that names the check that fits. The upload check and ready-check check 25 ask whether that part is filled in, with one reader (`scripts/lib/pr_user_summary.py --proof`). It also takes the older `RED -> GREEN` line, and check 25 takes a recording at the head instead. Whether the proof is the real thing and fits is the judge's question, or the chief's before a GO where no judge is owed; the kinds are in [`shell-and-tests.md`](../handover/worker-sections/shell-and-tests.md#tests).

`required.sh match` accepts a PR comment only when its author is an owner, member or collaborator, its last line is the marker for the current head commit, and it cites the manifest hash.

## Re-verifying merged drivers

`scripts/evidence/rerun-drivers.sh` re-runs merged drivers against the current HEAD, so a driver that rotted after its PR merged shows up.

A pull request is judged by the drivers it adds or changes and by the safety drivers. A driver is a safety driver when the file its `# mutate:` line names is on `scripts/ci/ci-trust-paths.txt` or in a hook or guardrail folder, when it names none, or when the merge base's rules say so (`scripts/evidence/driver-class.py`). `test-mutate-targets.sh` defers only unchanged ordinary drivers directly under `scripts/evidence/drivers/himmel/` with a regular file, a simple ASCII name and an `# evidence:` line.

The workflow `proofs-nightly` scans that directory once a night and writes one list into the run summary and the `proofs-list` artifact. It counts skipped files separately. On main it compares that list with the one of the last good run (`scripts/evidence/proofs-new.sh`): proofs that newly fail get one GitHub issue that names them, which reaches a running chief as one line. Known failures open nothing. An issue closes when none of its proofs fails any more. himmel-doctor's C150 shows the age of its last successful run and warns after 30 hours. To switch it off: `gh workflow disable proofs-nightly.yml`.

```bash
bash scripts/evidence/rerun-drivers.sh [--dir <path>] [--driver <path>] [--limit <N>] [--timeout <sec>] [--report <file>] [--report-only] [--shard <i>/<n>]
```

It defaults to `scripts/evidence/drivers/himmel/`. Each driver runs in a throwaway clone of HEAD (a plain copy outside a git checkout) with its own scratch `TMPDIR` and `HOME`, with a limit (`--timeout`, default 120 s; the night run gives 300 s). A driver that refuses a tree with `.git` gets one without. A driver that still works at its limit goes on and is told to end at five times the limit; what was seen is printed as a `[LOOK]` line. The last 20 lines of a broken driver's output go to stderr, so the job log tells why. The checkout is never touched. Each driver gets one class, printed as a TSV row `<driver> <class> <detail>` and counted in a final `RERUN-SUMMARY` line:

| Class | Meaning |
|---|---|
| `holds` | exit 0 and an `EVIDENCE-CLAIM holds` line |
| `broken` | any other exit, or no claim line |
| `timeout` | stopped at or after `--timeout`: it no longer worked, or it reached five times the limit |
| `obsolete-target` | its `# mutate:` target no longer resolves to a code line at HEAD |
| `skipped` | no `# evidence:` header |

It exits 1 when any driver is `broken`, `timeout` or `obsolete-target`, and 0 otherwise. `--report-only` always exits 0, for baseline triage sweeps. A bad flag or a missing driver dir exits 2. A committed driver runs from its copy in the HEAD clone; an uncommitted or untracked driver file runs in the live checkout.

### A merged driver moves into its path

A driver proves a claim for an open pull request. After merge, check which cases the end-to-end suite covers before retiring the driver. Each row in `scripts/ci/path-faults.tsv` names a path, its suite, the line to blank and the expected failure text.

- Add the driver's `# mutate:` line as a row and verify that the suite detects the fault. Keep the driver until its other cases and controls also have coverage.
- A new change adds its step to a path instead of keeping a driver, wherever a path already runs the changed file.
- A driver whose claim no path runs stays.

This changes nothing before the merge: an open pull request still records its own driver, and the check that asks for a proof is the same.

### The E2E-first driver bar

A driver proves a claim by running the real thing end to end: the real script on a fixture, the real suite, the real CLI. A driver that stubs the unit under test and asserts on the stub proves nothing, because it holds whatever the code does. Stub only what the sandbox cannot reach (network, credentials, a live service) and name that in `# not-shown:`.

### Obsolete drivers

A `broken`, `timeout` or `obsolete-target` driver is triaged, not ignored:

- The code changed on purpose and the claim is still true: fix the driver (and its `# mutate:` line) in a PR.
- The claim no longer applies because the feature was removed or replaced: delete the driver in a PR that says why.
- The driver fails because of the environment (a missing tool, a platform): record that in the sweep report and leave it.

## Not supported

- Browser pages and full-screen TUIs.
- Drivers that need credentials, a network, a VM or tools under the operator's home. The proof is then another check, named in the PR body.
- macOS. Recording is Linux only.
- Screen-grabbing a live desktop.

A leak found after publish needs the operator to delete the release by hand, and GitHub's image proxy may keep a copy for a while.

## Scratch

Host scratch is disk-backed and comes from `scripts/lib/himmel-tmp.sh`, never RAM `/tmp`. Only the bwrap guest namespace mounts its own `/tmp` and the guest `TMPDIR`. Those four lines of `record.sh` are the single allowlisted exception in `scripts/lint/no-tmp-literal-allow.tsv`.
