# PR evidence recordings

A behaviour PR shows what it changes with a Before | After recording of one committed driver, and the recording is tied to the proof the ticket owes. The Before side runs the driver at the PR base, the After side at the PR head. Both sides run the same driver bytes. A merged PR can be re-recorded at its merge commit to close the owed proof.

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
| 4 | `compose.mjs` | Builds the bundle and its `manifest.json`, and verifies a bundle. |
| 5 | `gate.sh` | The publish gate. Scans every byte about to be published, five ways, and fails closed. |
| 6 | `publish.sh` | Uploads the gated bundle to the evidence host and posts one comment on the PR. |
| 7 | `prove.sh` | After merge, re-records at the merge commit and writes the proof artifact the proof ledger accepts. |
| - | `required.sh` | Decides whether a PR needs evidence, and whether a PR comment satisfies it. Read by ready-check check 25. |

The pilot driver is `scripts/evidence/drivers/himmel/12408.sh`. It exercises `required.sh decide` and `match` on fixture files.

## The driver contract

A driver is one bash file at `scripts/evidence/drivers/<project>/<number>.sh`, committed in the PR. It carries header lines:

- `# evidence: <one line>`, the claim, exactly once.
- `# not-shown: <one line>`, one per path the driver does not exercise, at least one.
- `# size: <cols>x<rows>`, optional, default `160x45`, at most `200x60`.

The last non-empty output line is `EVIDENCE-CLAIM holds` with exit 0, or `EVIDENCE-CLAIM fails: <reason>` with exit 1. In a PR the Before side must fail and the After side must hold. In proof mode the After side must hold. Anything else is refused as `claim-mismatch`, so a sandbox setup error never counts as a Before failure.

Output is line-oriented UTF-8 text. Only LF, CR, BS, TAB, colour (SGR) and erase-in-line escapes are allowed. A driver never prints a key-shaped string, not even a fake one.

## Record modes

- **Sandboxed (default).** The driver runs under `/usr/bin/bwrap` (else `/bin/bwrap`, never found through `PATH`): no network, an empty home, no real home, no `/run`, no `.git`, and a clean environment. The checkout is a plain `git archive` tree. This is the only mode whose bundles can be published.
- **`--no-sandbox` (dev mode).** The driver runs on the host with a private scratch `TMPDIR`. Use it only to iterate on a driver you trust: a private `TMPDIR` does not stop the driver reading the real home or changing host files. The bundle is stamped `unsandboxed`, and `compose.mjs verify`, `publish.sh` and `prove.sh` refuse it.

Mode `pr` records Before and After. Mode `proof` records the After side only, at the merge commit.

## Toolchain pin

The toolchain is `secret-scan.mjs`, `gate.sh`, `record.sh`, `render.mjs`, `compose.mjs`, `publish.sh` and `prove.sh`, plus the redaction and gitleaks helpers and `.gitleaks.toml`. The stamp in each bundle names the `main` commit that ran. A test-only pin is stamped as test and is refused for a real publish.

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

## Proof binding

`prove.sh` writes no ledger row. It checks `published.json` against `manifest.json` and the final comment body, re-records the After side at the merge commit on `origin/main`, and writes a proof artifact that says `VERDICT CLOSE` only when that run holds. The existing proof validator and the `owe.sh close` path accept the artifact unchanged. It is cited in the decision JSON as a proof artifact path under `~/.himmel/state/evidence/<KEY>/`.

## Rules in `required.sh`

`required.sh decide` reads the ticket's Proof section and the changed paths and applies these rules in order:

1. An `Evidence: before-after` line together with an `Evidence: none` line is an error.
2. `Evidence: none (scope: <path glob>[, <path glob>...]) - <reason>` opts out, for the changed runtime paths inside the scope only. The reason is 10 or more characters and the chief judges it at GO. The rules below apply when a PR changes at least one runtime path, meaning a path that is not docs, tests or chore:
   - The reason must name a sandbox limit from "Not supported" below (network, credentials, a VM, macOS, nested namespaces, the operator's home, a browser or TUI, or a docs-only or comment-only change). A reason that names none, such as "unit tests are full proof", "suites are green" or "CI verifies it", is an error, so check 25 FAILs.
   - The scope names the paths the opt-out covers. `*` stays inside one path segment, `**` crosses segments, `**/` also matches no directory at all, and a trailing `/` covers a directory's subtree. A scope that covers every path (`**`, `*`, or a list such as `*, */**` that together reach a root file and a deep one), an absolute path, or a `..` is an error.
   - A runtime path outside the scope needs before/after evidence, and the refusal names up to three such paths. A later PR on the same ticket inherits the opt-out only for paths inside its scope.
   - An opt-out with no scope (the legacy form `Evidence: none - <reason>`) covers no runtime path, so a PR that changes one needs evidence. A PR that changes only docs, tests or chore files is still not required. To keep an opt-out, add the scope to the ticket's Proof line.
3. `Evidence: before-after` requires evidence.
4. Otherwise a PR changing only docs, tests or chore files is exempt, and any other PR requires evidence.

`required.sh match` accepts a PR comment only when its author is an owner, member or collaborator, its last line is the marker for the current head commit, and it cites the manifest hash. Evidence is required by default.

## Not supported

- Browser pages and full-screen TUIs.
- Drivers that need credentials, a network, a VM or tools under the operator's home. These use the scoped `Evidence: none` opt-out.
- macOS. Recording is Linux only.
- Screen-grabbing a live desktop.

A leak found after publish needs the operator to delete the release by hand, and GitHub's image proxy may keep a copy for a while.

## Scratch

Host scratch is disk-backed and comes from `scripts/lib/himmel-tmp.sh`, never RAM `/tmp`. Only the bwrap guest namespace mounts its own `/tmp` and the guest `TMPDIR`. Those four lines of `record.sh` are the single allowlisted exception in `scripts/lint/no-tmp-literal-allow.tsv`.
