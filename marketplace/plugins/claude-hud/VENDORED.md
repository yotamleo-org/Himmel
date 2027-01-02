# claude-hud — vendored fork (himmel)

This directory is a **vendored copy** of a fork of
[`jarrodwatts/claude-hud`](https://github.com/jarrodwatts/claude-hud) (MIT),
used by himmel as the statusline **renderer**. himmel wires it as a
single `node` process — `node <this-dir>/dist/index.js` — replacing the legacy
vendored bash statusline (supersedes the earlier statusline plus the 2026-05-16 cache patch).

Upstream `LICENSE` is retained verbatim. This is **not** a source of upstream
contributions; it exists so himmel controls the pin and can carry a small delta.

## Pin record (machine-readable — do not hand-edit the hash)

```
fork_repo:            https://github.com/yotamleo/claude-hud   # public fork
upstream_repo:        https://github.com/jarrodwatts/claude-hud
pinned_commit:        932c5de9578b182f025b781665eb745c1b4cd6f0  # v0.23.1
pinned_upstream_tree: 48c776d7916a37281b894c4bbfc9838332daf601  # git tree of pinned_commit (provenance)
vendored_tree_hash:   86e1c711e326b081cb555fcb5cfe3f4611695aa825008f0d8c0f0124650aaa9d  # sha256 over VENDORED.manifest
vendored_at:          2027-01-01
```

`pinned_commit` points at the **current upstream** base `932c5de` (v0.23.1); the vendored
tree is that base **without** upstream's GitHub bot **plus** himmel's delta
(`customLineCommand`, session-token cache split, context snapshot writer, git
answer cache) **plus** any dependabot lockfile bumps landed since the vendor (see **Fork delta**
below), so `vendored_tree_hash` reflects those deltas — it is a
self-consistency hash over the CURRENT tree, not a claim that the tree equals
`pinned_upstream_tree`. `fork_repo`
(`yotamleo/claude-hud`) is a public provenance mirror himmel does NOT install
from (himmel vendors the tree directly), so keeping it in sync is optional — the
drift guard gates on `vendored_tree_hash`, and the nightly upstream-drift guard
(`scripts/upstreams.json` → `claude-hud`) gates on `pinned_commit` vs upstream
HEAD. Re-run `scripts/statusline/check-hud-drift.sh --write` after any re-vendor,
and bump the `claude-hud` `pinned_commit` in `scripts/upstreams.json` to the same
SHA so the nightly guard reads CURRENT.

## Drift guard

`scripts/statusline/check-hud-drift.sh` (pre-commit, himmel-dev-only via
`.himmel-dev` — a no-op in non-contributor checkouts) recomputes a hash over
the **upstream-derived** files in this directory and fails if it diverges
from `vendored_tree_hash` without a pin bump.

**himmel-owned files (excluded from the drift hash — keep in sync with
`OWNED_RE` in both check-hud-drift twins):**
- `VENDORED.md` (this file — edit freely)
- `VENDORED.manifest` (machine-written by `--write`: the per-file hash list
  the aggregate is computed over; excluded because it cannot hash itself —
  never hand-edit)
- `.gitignore` (upstream's file, unchanged since v0.23.1: upstream now commits the
  one file in `dist/` itself)
- `config/**` (himmel's `himmel-config.json`, added in Phase 3)

Everything else here (incl. upstream `README.md`) is **upstream-derived** and
protected: editing it without bumping the pin trips the guard.

> **Deviation from plan (2026-07-06, documented):** the plan listed `README.md`
> as himmel-owned. We instead keep upstream `README.md` faithful (it carries the
> hud config-options docs Phase 3.1 references) and put the himmel fork-delta
> here in `VENDORED.md`. This keeps the vendored tree an exact upstream copy and
> makes the drift guard protect *more* upstream files, not fewer.

## Fork delta

This is the whole delta at the current pin. The dated entries further down are history and
describe older layouts.

- **Left out: upstream's GitHub bot.** `maintainer/`, `.github/workflows/maintain.yml`,
  `verify/maintainer.check.mjs` and `verify/lib/fake-github.mjs` are not vendored. They run an
  agent on GitHub's machines that holds tokens, changes users and firewall rules with `sudo`,
  and posts and merges. The HUD does not use them and upstream does not ship them to users
  either (`files` in `package.json`). `CLAUDE.md` and `ARCHITECTURE.md` still name them.
- **Left out: upstream's end-to-end check.** `verify/e2e.check.mjs` with its two helpers
  `verify/lib/claude-code.mjs` and `verify/lib/fake-api.mjs`. It downloads a Claude Code and
  installs the plugin into it; himmel never runs it, and himmel's own rule lets only named files
  run a plugin install. `verify/run.mjs` takes every check it finds, so it needs no change.
- **`display.customLineCommand`:** a shell command from the user's own config whose output (up
  to 10 lines of 200 characters, 3 s, 10 KB) becomes the HUD's last lines. It needs
  `CLAUDE_HUD_ALLOW_EXTRA_CMD`. New file `custom-line-cmd.mjs` runs it; `collector.mjs` reads the
  key and offers the `customLines` probe; `hud.mjs` passes it in; `src/extra-cmd.ts` cleans and
  cuts the output; `src/main.ts`, `src/channel.ts`, `src/types.ts`, `src/render/expanded.ts` and
  `src/render/compact.ts` carry and append it; `src/config.ts` and `src/schema.ts` know the key
  (cut, never sanitized: the string is executed). `hud set` refuses it (`src/commands.ts`,
  `CAPABILITY_KEYS`). Test: `tests/custom-line-cmd.test.js`.
- **Context snapshot writer:** `context-cache.mjs`, called by `hud.mjs` once the input is read,
  writes `<config>/plugins/claude-hud/context-cache/<sha256(resolved transcript path)>.json` for
  `scripts/context-fill.sh`. Path, field names and types must stay as they are. It does not run
  on a Node below 22.18, where the HUD prints only its upgrade line.
  Test: `tests/context-cache.test.js`.
- **Git answer cache:** `git-cache.mjs`, used by the git probes in `collector.mjs`, keeps git's
  raw answers per worktree in
  `${XDG_CACHE_HOME:-~/.cache}/himmel/claude-hud-git-<hash of worktree path>.json`, keyed on the
  `HEAD` file, the commit it names, the index's time and size, and `packed-refs`, for 5 s. A
  timeout is never kept. It is off when `GIT_DIR`, `GIT_WORK_TREE`, `GIT_INDEX_FILE`,
  `GIT_COMMON_DIR` or `GIT_CEILING_DIRECTORIES` is set. Test: `tests/git-cache.test.js`.
- **Session-token cache split:** `cache-w` and `cache-r` instead of one `cache` figure
  (`src/render/parts.ts`, `format.cacheWrite` / `format.cacheRead` in every `src/i18n/` file,
  `tests/render.test.js`, `tests/golden/expected.txt`).
- **Golden fixture home:** `home/user` instead of upstream's folder name in
  `tests/golden.test.js` and `tests/golden/expected.txt`.
- **Settings of the collector:** `userSettings` in `collector.mjs` lets a section that is no
  object in `claude-hud.json` hide the one in `config.json`, as `mergeOverrides` in
  `src/config.ts` does, so `"display": null` also stops `customLineCommand`. Test:
  `tests/custom-line-cmd.test.js`.
- **Old-Node line:** `hud.mjs` says "Update Node to see the status line." instead of naming
  `/hud`, which himmel does not install (`verify/launcher.check.mjs` expects it, and copies
  himmel's three own `.mjs` files too).
- **No model in a help text:** the text for `display.showAgentEffort` in `src/schema.ts` says
  "model name" in its example instead of naming one model. To offer upstream.
- **Plugin versions:** `.claude-plugin/plugin.json` and `.claude-plugin/marketplace.json` keep
  himmel's own `version`.

- **Re-vendored to upstream v0.23.1 `932c5de` (2027-01-01):** upstream rebuilt the tool.
  There is no build any more: Node 22.18 or newer runs the TypeScript in `src/` directly, in a
  second process that Node's permission model and `fence.mjs` shut in (no programs, no network, writes only to
  `<config>/plugins/claude-hud/data/`). `hud.mjs` starts it, `collector.mjs` is the only file
  that runs git, `fence.mjs` limits imports, and `dist/index.js` is now a three-line stub, so the
  wired command stays the same. `commands/` became the `/hud` skill (`skills/hud/`) and
  `hud install` (`install.mjs`); himmel uses neither. New files beside the config: `data/`,
  `stripped/` and `heartbeat.json` (the last render's input, mode 0600). Applied by copying
  upstream's tree and porting the delta above by hand. Absorbed by upstream: the removal of the
  `c8` coverage tool, and with it the `brace-expansion` and `cross-spawn` lockfile floors (none
  of the three is in the lockfile now). The `display.customLineCommand` row in `README.md` went
  with upstream's option table; `hud schema` describes the key. `tests/golden/expected.txt` was
  edited by hand for the cache split.

- **Display config:** `config/himmel-config.json` sets
  `display.showEffortLevel: true` and `display.contextValue: "both"` so the
  status line shows the effort level and the context window size (`45% (90k/200k)`).
  Config only, no source change; `plugin.json` was bumped to 0.11.4 (ahead of upstream
  0.11.3) so `claude plugin update` picks the config up. The re-vendors below
  superseded that bump (version equalled upstream's version); `plugin.json` stays at
  `0.12.1` until a release cut changes it (plugin versions move only in the release-cut PR).

- **Re-vendored to upstream v0.14.1 `83e98cf` (2026-10-31, fork-drift
  issue #2809):** +6 commits past `cf95a32`. Upstream work: the opt-in
  `display.showLaunchDir` option that keeps the launch directory visible
  (`src/config.ts`, `src/render/parts.ts`, README rows), file links to non-ASCII
  paths open on Windows (`src/utils/hyperlinks.ts`, new `tests/hyperlinks.test.js`),
  and the v0.14.0 and v0.14.1 release prep. Applied as the upstream
  `cf95a32..83e98cf` diff minus `dist/` and `.claude-plugin/` onto the vendored
  tree. One file needed hand work: the two new `tests/golden/expected.txt` blocks
  were inserted by hand because the vendored file's fixture home path differs
  from upstream's. No himmel delta was dropped. `dist/`
  rebuilt from source (`npm ci --ignore-scripts && npm test`): 451 tests, 445 pass,
  0 fail, 6 skipped. `plugin.json` moves 0.12.1 to 0.12.2: a PR that changes a
  plugin bumps its version, which supersedes the earlier "versions
  move only in the release-cut PR" note below.

- **Re-vendored to upstream v0.13.1 `cf95a32` (2026-10-26, fork-drift
  issue #2809):** +6 commits past `3bb6835`. Upstream work: every untrusted label
  is cut on a grapheme boundary (`src/utils/sanitize.ts` and the callers in
  `src/auth.ts`, `src/external-usage.ts`, `src/jj.ts`, `src/model-source.ts`,
  `src/render/*`, `src/stdin.ts`, `src/transcript.ts`), the v0.13.1 release prep,
  and two README notes on short refresh intervals on Windows. Applied as the
  upstream `3bb6835..cf95a32` diff minus `dist/` and `.claude-plugin/` onto the
  vendored tree, all hunks clean. `plugin.json` stays `0.12.1` (the release-cut
  rule owns the version). No himmel delta was dropped. `dist/` rebuilt from source
  (`npm ci --ignore-scripts && npm test`): 446 tests, 441 pass, 0 fail, 5 skipped.

- **Re-vendored to upstream v0.13.0 `3bb6835` (2026-10-24, fork-drift
  issue #2809):** +12 commits past `a759168`. Upstream work: grapheme
  and emoji-safe truncation of activity labels (`src/utils/truncate.ts`,
  `src/render/activity.ts`, `src/extra-cmd.ts`, `src/external-usage.ts`), the
  transcript parser ignores replayed tool blocks in API request blobs and drops
  deleted tasks from the todo progress (`src/transcript.ts`, new golden case and
  fixture), `cost` can be placed in `elementOrder` (`src/config.ts`,
  `src/render/expanded.ts`, `src/render/parts.ts`), and the release prep. Applied
  as the upstream `a759168..3bb6835` diff minus `dist/` onto the vendored tree. Two
  hunks needed hand work: `.claude-plugin/plugin.json` keeps its `0.12.1` (the
  release-cut rule owns the version), and two `tests/golden/expected.txt` blocks
  were inserted by hand because the vendored file's home path differs from upstream's. No himmel delta was dropped. `dist/`
  rebuilt from source (`npm ci --ignore-scripts && npm test`): 443 tests, 438 pass,
  0 fail, 5 skipped.

- **Re-vendored to upstream v0.12.0 `a759168` (2026-10-21, drift sweep):** +6 commits past `5621429`. Upstream work: the transcript parser
  reads only what was appended since the last render (`src/transcript.ts`, saved
  parser state for the 32 most recent transcripts, new tests), a
  `display.showAgentEffort` option for subagent reasoning effort (`src/effort.ts`,
  `src/render/activity.ts`, `src/config.ts`, `src/types.ts`, README rows), an
  `@types/node` 26.6.4 to 26.6.5 dev bump, and the release prep with compiled
  `dist/`. Applied as the upstream `5621429..a759168` source diff onto the
  vendored tree. Two hunks needed hand work: `.claude-plugin/plugin.json` took
  upstream's `0.12.0` over himmel's `0.11.4`, and the second `src/index.ts` hunk
  (the `readTranscript` wrapper, `parseTranscript(path, os.homedir())`,
  `addSubagentEfforts`) was applied by hand next to himmel's `customLineCommand`
  `Promise.all` entry (`parts.ts` took a fuzz-2 import hunk; the himmel
  session-token cache split there is unchanged). No himmel delta was dropped.
  `dist/` rebuilt from source (`npm ci --ignore-scripts && npm run build`) and
  differs from upstream's only in the files the himmel delta touches. `npm test`:
  412 tests, 407 pass, 0 fail, 5 skipped. The `brace-expansion` 5.0.12 lockfile
  floor is unchanged (upstream's lockfile diff does not touch it).

- **Re-vendored to upstream v0.11.3 `5621429` (2026-10-17, fork-drift
  issue #2809):** +4 commits past `02d73c4`. Upstream work: background agents
  whose completion notice arrives as a `queued_command` attachment are now
  completed in the transcript parser (`src/transcript.ts`, with a test row), an
  auto-update README note, and the release prep with compiled `dist/`. Applied as
  the upstream `02d73c4..5621429` diff onto the vendored tree (clean, no hunk
  touched the himmel delta); every file outside the himmel delta and the
  brace-expansion lockfile floor is byte-identical to upstream `5621429`, built
  `dist/` included.

- **Re-vendored to upstream v0.11.2 `02d73c4` (2026-10-13, fork-drift
  issue #767):** +3 commits past `45b5885`. Upstream work: the transcript parser
  keeps the last real context size over zero-usage records, plus the release prep
  and compiled `dist/`. Applied as the upstream `45b5885..02d73c4` diff onto the
  vendored tree (clean, no hunk touched the himmel delta); every file outside the
  himmel delta and the brace-expansion lockfile floor is byte-identical to upstream
  `02d73c4`, built `dist/` included.

- **Re-vendored to upstream v0.11.1 `45b5885` (2026-10-13, fork-drift
  issue #767):** +15 commits past `33b51db`. Upstream work: the GHSA-fq7j-8hxj-jfqh
  security fix (git status no longer runs a repository's own `core.fsmonitor` or
  filter-driver commands; `--ignore-submodules=dirty`), line diffs via
  `git diff-index` so a timed-out render can't leave `.git/index.lock`, a
  cross-process lock on the cost ledger, an idle timeout for stalled stdin,
  fork-agent completions without `<tool-use-id>`, a placeable `sessionTokens`
  element, and upstream's `@types/node` 26.6.2 to 26.6.4 dev bump. Applied as the
  upstream `33b51db..45b5885` source diff onto the vendored tree: every hunk landed
  cleanly except two, both against the himmel delta. `.claude-plugin/plugin.json`
  took upstream's `0.11.1` over himmel's `0.10.1`. Upstream's new
  `tests/render.test.js` row for `sessionTokens` was carried with the session-token cache split
  `cache-r` label in place of upstream's `cache`. `dist/` rebuilt from source
  (`npm ci --ignore-scripts && npm test`, 399 pass, 5 skipped, 0 fail). Every file
  outside the himmel delta and the brace-expansion lockfile floor (still 5.0.12)
  is byte-identical to upstream `45b5885`, built `dist/` included.

- **Re-vendored to upstream v0.10.0 `33b51db` (2026-10-12):** +19
  commits past `d46bbd7` (v0.9.0), the upstream architecture rewrite:
  `src/render/lines/*` is gone (elements now live in `render/parts.ts`,
  `context.ts`, `usage.ts`, `vcs.ts`, `lines.ts`, `activity.ts`, arranged by
  `expanded.ts` / `compact.ts`), config and transcript handling were rewritten,
  and the HUD now trusts the stdin `cost`, `version` and `session_name` fields.
  The layout moved, so the himmel delta was **ported by hand onto the new
  layout** (nothing resurrected from the old tree) and each feature is pinned by
  a test row that fails against pristine upstream:
  - **`customLineCommand`**: `src/custom-line-cmd.ts` carried as-is;
    wiring in `src/config.ts` (default `''`, inline `.slice(0, 500)` rule — the
    string is EXECUTED, so it must not go through the display sanitizer),
    `src/index.ts` (runs in the existing `Promise.all`), `src/types.ts`
    (`customLines`), `src/render/expanded.ts` and `src/render/compact.ts`
    (append the lines last), README rows. Tests: `tests/custom-line-cmd.test.js`.
  - The claudex lane delta (`isClaudexLane`, its `status.unmeasured` and
    `format.configured` labels and `tests/claudex-lane.test.js`) was removed with the
    lane.
  - **Session-token cache split** (display preference): separate
    cache-write / cache-read figures in `sessionTokensSummary`
    (`src/render/parts.ts`, `format.cacheWrite` / `format.cacheRead` i18n keys).
    `tests/render.test.js` zh row and `tests/golden/expected.txt` updated.
  - **Context snapshot writer** (kept deliberately): v0.10.0 deleted
    `src/context-cache.ts`, but `scripts/context-fill.sh` (console 45% handover
    trigger, worker context guard, arm-resume) reads
    `<config>/plugins/claude-hud/context-cache/<sha256(resolved transcript path)>.json`.
    The file is re-added **write-only** and called from `src/index.ts` before the
    usage lookup. Path and JSON fields (`used_percentage`, `remaining_percentage`,
    `current_usage`, `context_window_size`, `saved_at` ms, `session_name`) are
    byte-compatible with the v0.9.0 writer; it also keeps the #743 rule (0% with
    live `current_usage` is cached as a derived percent). Dir mode 0700, file
    mode 0600, 3s write TTL, 1% sampled sweep (7 days / 100 entries).
    `scripts/context-fill.sh` is untouched. Test: `tests/context-cache.test.js`
    runs the built HUD on a fixture transcript, then `context-fill.sh --percent`.
  - **Dropped (with reasons):**
    - Prompt-cache economics row and its non-blocking all-sessions
      scan hardening: upstream deleted `MODEL_PRICING` and
      `estimateSessionCost`, which the row was built on. Console ruling: drop.
      `scripts/lib/test-wire-statusline.sh` / `.ps1` left untouched. Follow-up if
      wanted.
    - The `opusplan` / `haikuplan` repricing and the Sonnet 5 promo
      cutover removal: moot, v0.10.0 has no estimate path.
    - Trimmed `CLAUDE.md`: upstream's file is now ~36 lines, so
      there is nothing left to trim.
    - Leak-scanner markers on upstream fixture lines and the
      bun-only `withHome` test isolation: the upstream tests were
      rewritten and the dropped lines no longer exist.
  - **Lockfile:** upstream pins `brace-expansion` 5.0.6; re-applied the 5.0.9
    floor lockfile-only (`npm update brace-expansion --package-lock-only
    --ignore-scripts`, resolves 5.0.12, `package.json` unchanged).
  `dist/` rebuilt from source (`npm ci --ignore-scripts && npm run build`).
  Upstream suite in a clean env: see the PR body for the count and verdicts.
  Note upstream's `README.md` / `CLAUDE.md` say `dist/` is built by CI and never
  committed; himmel commits it because the statusline wires `dist/index.js`.


- **Landed (Phase 3.3, `extra-cmd`=B — see the plan §Decisions):** a
  generic `customLineCommand` capability. When `display.customLineCommand` is set
  AND the ACE gate `CLAUDE_HUD_ALLOW_EXTRA_CMD` is enabled, the renderer runs that
  command once per render: it pipes the session stdin JSON to the command's stdin,
  runs it in the session CWD, bounds it by a timeout (3s) + output cap (10KB / 10
  lines), sanitizes each line, and appends the command's **multiline** stdout as
  additional HUD lines. Files: new `src/custom-line-cmd.ts` (+ built `dist/`);
  wiring in `src/config.ts`, `src/index.ts`, `src/types.ts`,
  `src/render/index.ts` (pre-v0.10.0); tests in `tests/custom-line-cmd.test.js`. himmel's own
  render logic (the where-are-we composer) stays in himmel `scripts/`, **not** in
  this fork — this fork carries only the generic capability. Carried through
  every re-vendor since; see the v0.10.0 entry above for the current wiring
  (file paths below are the pre-v0.10.0 layout).

- **Claudex-lane labels (2026-09-12):** under `CLAUDEX_LANE_OK=1`
  (a Claude Code harness driving Codex, not Claude) the renderer no longer
  shows Claude-specific stdin fields that don't apply: `resolveModelName`
  (`src/stdin.ts`) reads `CODEX_MODEL`/`ANTHROPIC_MODEL` instead of the stdin
  model label; cost estimation/native-cost lookup (`src/cost.ts`) is gated off
  the same way as the existing Bedrock/Vertex gates, and the cost slot
  (`src/render/lines/cost.ts`) renders the literal `status.unmeasured` instead
  of disappearing; the context bar (`src/render/lines/identity.ts`) gains a
  `format.configured` suffix since the denominator is a config value, not a
  measured window. Two new i18n keys across all locales. `dist/` rebuilt from
  source.

  > **Coexists with upstream's own `extra-cmd` (since v0.6.0):** upstream grew
  > `src/extra-cmd.ts`, gated by the SAME env `CLAUDE_HUD_ALLOW_EXTRA_CMD` but a
  > DIFFERENT contract — a `--extra-cmd` **CLI arg** whose command emits JSON
  > `{label}` for ONE labelled line. himmel's `customLineCommand` is a **config
  > field** appending **raw multiline** stdout. The two are independent and both
  > wired; himmel uses `customLineCommand` (via `scripts/statusline/hud-custom-lines.sh`),
  > upstream's `extra-cmd` stays dormant (himmel sets no `--extra-cmd`).

- **Re-vendored to upstream v0.6.0 (2026-07-21, issue #469):** the
  two previously-carried deltas were **dropped as upstream-absorbed**:
  - The carried PRs jarrodwatts/claude-hud#650 + #646 are now **merged
    upstream** — the re-vendor takes upstream's versions (which evolved beyond the
    carried hunks: transcript dedup now uses `normalizeMessageId` + a capped set +
    an id-OR-usage-fingerprint fallback).
  - The CR-salvage hardening (a `transcript.ts` id-less-fallback
    comment + no-id/opt-in-default tests) is **superseded**: upstream now
    implements the id-less fallback explicitly with its own comment + coverage,
    and the old "id-less ⇒ accumulate as-is" test asserts behaviour upstream
    changed (id-less entries now dedup by usage fingerprint). Kept only where
    still additive; the obsolete no-id test was dropped.

- **Re-vendored to upstream `e39bafc` (2026-07-21, fork-drift issue
  #491):** +2 commits past v0.6.0 — upstream `adec51e` "add safe Jujutsu status
  indicators (#685)" + its `dist/` compile. New upstream files (`src/jj.ts`,
  `src/render/vcs-status.ts`, `tests/jj.test.js`) plus a refactor routing git
  status through the new `vcs-status` abstraction (`src/git.ts`, `src/config.ts`,
  `src/index.ts`, `src/render/lines/project.ts`, `src/render/session-line.ts`).
  **Inert for himmel:** himmel repos are git, not Jujutsu — `src/jj.ts` detection
  returns false and the renderer falls back to git, so behaviour is unchanged on
  every himmel machine. Adopted per the Tier-A "always sync + additive" policy
  to keep the carried delta small. himmel's `customLineCommand` delta
  is preserved — the `src/config.ts` + `src/index.ts` 3-way merges were clean
  (both upstream's jj wiring and himmel's customLineCommand wiring coexist);
  `tests/custom-line-cmd.test.js` stays 6/6. The jj tests are inert where the `jj`
  binary is absent (skip); the only new Windows failures are EPERM on symlink
  fixtures in `tests/jj.test.js` (platform, not code).

- **Re-vendored to upstream `ef5f1c8` (2026-08-26, fork-drift issue
  #518):** +49 commits past `e39bafc`, upstream release **v0.8.0**. Notable
  upstream work: a `git-runner.ts` / `windows-git-worker.ts` pair that bounds git
  invocations and kills orphaned Windows git processes; per-`CLAUDE_CONFIG_DIR`
  config overrides (`~/.claude/claude-hud.json`, layered over the shared
  `plugins/claude-hud/config.json` — bounded to 64KB, symlinks + `__proto__`-class
  keys rejected); prompt-cache TTL detection and expiry display; MCP-error
  surfacing on the environment line; Claude 5 / MiniMax pricing and endpoint
  labels; a configurable effort format, clock hour-cycle and `display.rightAlign`;
  and stale-completed-agent expiry. All three himmel deltas re-applied; the
  re-vendor was a `git rebase` of the carried delta onto `ef5f1c8` with **one**
  conflict, in `src/config.ts`: upstream replaced the inline
  `typeof … ? .slice(n)` display-field validation with a `validateDisplayText()`
  helper. Resolved by taking upstream's helper for its own fields and **keeping
  the inline slice for `customLineCommand`** — that string is EXECUTED, not
  displayed, and `validateDisplayText` runs `sanitizeDisplayText`, which strips C0
  (newline/tab included) and would silently rewrite a multi-line command. The
  reason is carried as a comment at the call site. `dist/` was rebuilt from source
  (`npm ci && npm run build`); `tests/custom-line-cmd.test.js` stays 6/6, and the
  upstream suite shows **no net-new failures** against a pristine `ef5f1c8`
  baseline on Windows (39 failures here vs 40 on pristine upstream — all
  pre-existing platform failures: symlink EPERM, `cmd.exe` shim resolution,
  CLAUDE_CONFIG_DIR cache paths).

- **Stale cost-estimate pricing + session token totals (2026-08-27):** two independent fixes to the `estimateSessionCost` fallback
  path (only exercised when stdin `cost.total_cost_usd` is absent — native
  cost still wins in `resolveSessionCost`), verified against the `claude-api`
  skill's pricing reference rather than memory:
  - Repriced the `opusplan`/`haikuplan` enterprise-alias rows in
    `src/cost.ts` from retired model-generation prices ($15/$75, $0.80/$4) to
    the current default model in each tier ($5/$25 Opus 5, $1/$5 Haiku 4.5).
    `sonnetplan` was already correct ($3/$15, matches Sonnet 4.6) — left
    unchanged. Upstream-worthy: file against upstream too (roster).
  - Removed the Sonnet 5 date-keyed promo cutover (`SONNET_5_PROMO_END_MS`,
    flat $2/$10 before 2026-09-01 UTC then $3/$15 after) — the claude-api
    skill's current pricing reference lists Sonnet 5 at a flat $2/$10 with no
    scheduled increase corroborated anywhere; kept as a permanent
    `MODEL_PRICING` row instead of an unverified future price hike.
    Upstream-worthy alongside the alias fix.
  - Harness-local display preference, NOT upstream-worthy: split the
    session-tokens line's combined "cache" figure
    (`src/render/lines/session-tokens.ts`) into separate cache-write and
    cache-read totals (new `format.cacheWrite`/`format.cacheRead` i18n keys,
    all 3 locales), so the existing input/output/cache/sum display shows all
    four `SessionTokenUsage` buckets distinctly as asked, rather
    than lumping cache-creation and cache-read into one number.

  `dist/` rebuilt from source (`tsc` typecheck clean). Test suite: 1040
  pass / 39 fail / 7 skip on Windows, identical failure set to the pristine
  `ef5f1c8` baseline (symlink EPERM, `cmd.exe` shim resolution,
  `CLAUDE_CONFIG_DIR` cache-dir permission bits — all pre-existing platform
  failures, none touching `cost.ts`/`session-tokens.ts`/i18n).

- **Re-vendored to upstream `939eb66` (2026-08-30, fork-drift issue
  #518):** +10 commits past `ef5f1c8` (v0.8.0), of which 3 are `build: compile
  dist/ [auto]` and 1 is docs-only. Upstream work absorbed:
  `feat(cost)` an opt-in `display.showDailyCost` daily cumulative-spend ledger
  (new `src/daily-cost.ts` + `tests/daily-cost.test.js`); `feat(usage)` a
  `display.showModelScopedUsage` toggle; `fix(config)` closing a TOCTOU between
  config validation and read (`src/config.ts`); `fix(cache)` anchoring the
  prompt-cache clock to request start and rendering it as `until <time>`;
  `--no-optional-locks` on `git diff --numstat` so a timed-out poll cannot leave
  `.git/index.lock` behind; async-agent (`isAsync` / `status: async_launched`)
  handling in `src/transcript.ts`; and zh-docs + CONTRIBUTING updates. All three
  himmel deltas re-applied by rebasing the carried delta onto `939eb66`: **no
  `src/` conflict this round** - the only content conflict was `CHANGELOG.md`
  (both sides appended under `## [Unreleased]`; resolved by merging both entry
  sets), plus generated `dist/` sourcemaps that `npm run build` rewrites anyway.
  The earlier `src/config.ts` resolution still stands: `customLineCommand`
  keeps the inline `.slice(n)` validation rather than upstream's
  `validateDisplayText()` helper, and upstream's TOCTOU fix landed elsewhere in
  the file. `dist/` rebuilt from source (`npm ci && npm run build`);
  `tests/custom-line-cmd.test.js` stays 6/6, and the upstream suite shows **zero
  net-new failures** against a pristine `939eb66` baseline built and run in the
  same scratchpad on Windows (76 distinct failing test names on both sides,
  identical sets - symlink EPERM, `cmd.exe` shim resolution, `CLAUDE_CONFIG_DIR`
  cache paths).

  **`src/context-cache.ts` is byte-identical across `ef5f1c8..939eb66`** (source
  and the compiled `dist/`), so the snapshot schema (`used_percentage`,
  `context_window_size`, `saved_at`, `session_name`), the `sha256(transcript
  path)` key and the `context-cache/` directory name are all unchanged -
  himmel's `scripts/context-fill.sh` needs no compat fix; its suite
  is green at this pin.

- **Re-vendored to upstream v0.9.0 `d46bbd7` (2026-10-01):** +38
  commits past `939eb66` (v0.8.0 + 10), including our upstreamed #743 (context
  cache stays fresh when `used_percentage` is 0 but `current_usage` is real) and
  #744 (test clock pin). Upstream work absorbed: opt-in `display.showCacheHitRate`
  (`cache-hit-rate.ts`), `display.usagePace` (`usage-pace.ts`),
  `display.showWeeklyCost` (`daily-cost.ts` now exports `getCostTotals`),
  `gitStatus.showWorktree`, 1-hour prompt-cache writes priced at 2x input, the
  Claude Code version read from stdin, `CLAUDE_CONFIG_DIR`-aware `.claude.json`
  lookup, and speed measured from API time. Carried himmel deltas all re-applied
  by rebasing onto `d46bbd7` (config, cost, claudex-lane, session-tokens,
  prompt-cache economics, `customLineCommand`, trimmed `CLAUDE.md`, test-isolation
  fixes). Conflicts, all resolved by keeping both sides' features:
  - `src/config.ts`, `src/render/lines/index.ts`, `CHANGELOG.md`: upstream's
    `showCacheHitRate` and himmel's `showPromptCacheEconomics` coexist (different
    rows: a session hit-rate figure vs the read/write/net/cost economics row).
  - `src/index.ts`, `src/render/lines/cost.ts`: import lists unioned (upstream's
    `resolveStdinClaudeCodeVersion` / `getCostTotals` plus himmel's
    `runCustomLineCommand` / `isClaudexLane`).
  - **Dropped as now upstream:** himmel's flat-rate cache-write computation in
    `estimateSessionCost` (via `resolveEffectiveCachePricing`) — upstream now
    prices 1-hour writes at 2x, so `estimateSessionCost` takes upstream's version.
    `resolveEffectiveCachePricing` stays, but only for the economics row (flat
    5-minute write rate; its comment now says so). Required type fix:
    `SessionTokenUsage` gained `cacheCreationOneHourTokens`, so
    `EMPTY_TOKENS` in `prompt-cache-economics.ts` sets it to 0.
  - **Still carried (upstream lacks them):** the enterprise-alias
    repricing and removal of the Sonnet 5 date cutover (upstream still has
    `SONNET_5_PROMO_END_MS`), `customLineCommand`, claudex-lane labels, the
    cache-economics rows and the session-tokens cache split.

  No package was updated beyond the pin: `package.json` is byte-identical to
  upstream and `package-lock.json` differs only by the carried `brace-expansion`
  5.0.9 floor below. `dist/` rebuilt from source (`npm ci --ignore-scripts &&
  npm run build`). Upstream suite in a clean env (`scripts/lib/clean-sandbox.sh`):
  1242 tests, 1236 pass, 0 fail, 6 skipped. Run with the lane's ambient env
  (`CLAUDE_CONFIG_DIR`, `ANTHROPIC_MODEL` set) instead and fixture-based tests
  read the operator's real config and fail, on pristine `d46bbd7` too.
  `src/context-cache.ts` changed (#743, frame selection only): the snapshot
  schema, `sha256(transcript path)` key and `context-cache/` directory are
  unchanged, so `scripts/context-fill.sh` needs no change and its suite is green.

- **Dependabot SECURITY-update lockfile bumps (automated, on top of the pin):**
  `.github/dependabot.yml` deliberately does NOT list
  `/marketplace/plugins/claude-hud` — scheduled *version* updates are not wanted
  on a vendored tree (they would drift it away from `pinned_commit` every week
  and demand a re-record each time; the tree is meant to move on re-vendors).
  Dependabot **security** updates are repo-level and alert-driven, though: they
  fire on any lockfile GitHub detects, config directory or not. So a security
  bump can land here WITHOUT a re-vendor, and the vendored tree then legitimately
  differs from `pinned_upstream_tree` by those hunks. Landed so far:
  (all struck at v0.23.1, whose lockfile has neither package)
  `brace-expansion` 5.0.6 → 5.0.7 (dev-only transitive, PR #1374 /
  `a386a624`); `brace-expansion` 5.0.7 → 5.0.9
  (dev-only transitive via minimatch `^5.0.2`, dependabot alert #26)
  — carried until v0.23.1:
  upstream `939eb66`, `d46bbd7` (v0.9.0) and `33b51db` (v0.10.0)
  still pin `brace-expansion` 5.0.6, so the `ef5f1c8`, `939eb66` and `d46bbd7`
  re-vendors kept the 5.0.9 floor per the re-vendor rule below rather than taking upstream's
  lockfile; `cross-spawn` 7.0.6 → 7.1.2 (dev-only transitive, Dependabot
  PR #6541, lockfile-only, `package.json` unchanged). Dependabot does NOT run
  `check-hud-drift.sh --write`, so each such bump needs a follow-up pin re-record
  commit (`--write`, then commit `VENDORED.md` + `VENDORED.manifest`) or every
  contributor commit trips the pre-commit drift gate. `pinned_commit` /
  `pinned_upstream_tree` / `vendored_at` stay UNCHANGED for these — they record
  the upstream base, and a bump is not a re-vendor.

  **Re-vendor rule for these bumps — do NOT blindly take upstream's lockfile.**
  A re-vendor supersedes a bump listed here ONLY when the incoming upstream
  lockfile pins the same version or newer. If upstream is still behind (e.g.
  upstream at `brace-expansion` 5.0.6 while the entry below records 5.0.7),
  taking upstream's lockfile wholesale DOWNGRADES a patched dependency, and
  re-recording the pin afterwards would bless that regression — the drift guard
  hashes the tree for self-consistency and cannot tell a downgrade from any
  other change. Re-apply the bump on top of the re-vendored tree instead
  — lockfile-ONLY, so a dev-only transitive package does not become a direct
  dependency:

  ```sh
  # in marketplace/plugins/claude-hud/
  npm update <pkg> --package-lock-only --ignore-scripts
  git diff --exit-code package.json   # MUST be unchanged
  # then confirm the resolved version + integrity moved to the recorded floor
  ```

  (`npm install <pkg>@<ver>` is the WRONG tool here — it writes the package into
  `package.json` `dependencies`, and the follow-up `--write` would bless that as
  a vendored delta.) Then `--write`. Only strike an entry from the list once
  upstream has actually caught up.

  This rule is prose, not an enforced gate: `check-hud-drift.sh` hashes the tree
  for self-consistency and has no notion of a version floor, so a re-vendor that
  downgrades still passes if the reviewer misses it. Machine-enforcing the floor
  is tracked separately.
