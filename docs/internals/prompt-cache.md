# Prompt cache — the verified model, the audit, and the eval

A prompt-cache claim in this repo is **not true until the eval shows it**. The
eval is `scripts/eval/cache-probe.sh` (read-only; reads session transcript
JSONL `usage` rows) and its fixture suite `scripts/eval/test-cache-probe.sh`.
This doc states the model the eval supports, the audit of every claim found in
the tree, and the exact re-run commands.
A packaged write-up (method, fresh results, limits) is in [`docs/evals/prompt-cache.md`](../evals/prompt-cache.md).

## The model (what the measurements support)

- The cached prefix is tools → system → messages. A change invalidates its own
  level and everything after it. Default TTL is 5 minutes and refreshes on each
  use; a 1-hour tier exists (write 2× base, 5-minute write 1.25×, read 0.025× to 0.1× by model, see
  the per-model price under Judge subagent TTL).
  Official: <https://platform.claude.com/docs/en/build-with-claude/prompt-caching>.
- Preserved thinking (reported from
  <https://platform.claude.com/docs/en/build-with-claude/preserved-thinking>,
  not independently verified here): on Fable 5.1, Opus 5.5, Sonnet 5.5 and
  Mythos 5.1 the API validates each thinking block's signature against the
  prefix before it; an edit to that prefix is a 400 on accounts created after 2026-08-31
  (older accounts only log it). **Edits that invalidate thinking also restart the cache**:
  editing an earlier message, changing the system prompt or tools, or clearing
  tool results. The cache-safe shape is therefore **append-only messages with a
  fixed system prompt and fixed tools** (audit row 10).
- `MEMORY.md` and `CLAUDE.md` are read at session start (and after compaction)
  and live in that session's **message history**. Editing either on disk does
  not touch a running session's already-built prompt, so it cannot invalidate
  that session's cache. Official:
  <https://code.claude.com/docs/en/memory> (load and 200-line / 25 KB cap),
  <https://code.claude.com/docs/en/context-window>. The same holds for any
  workspace file a session is not re-reading (graph.json, graphify-out/).
- The cost of an index edit is one extra cache write for each session
  **started or compacted afterwards**; its size (about 4k tokens) is an
  estimate from the index size, not measured (audit row 9).
- A session's first request reads a warm shared prefix (system + tools).
- An idle gap at or past the session's TTL re-pays the whole prefix on wake; a
  shorter gap does not. That, not "burning" anything while idle, is the cost of
  a parked worker.
- A full-prefix rewrite that coincides with an event is only evidence against
  the event once compaction and TTL expiry are ruled out — the probe does that.

## Audit of every prompt-cache claim in the tree

TRUE / FALSE / UNVERIFIED, each with the eval scenario (a fixture in
`scripts/eval/fixtures/cache-probe/<scenario>/`, asserted in
`test-cache-probe.sh`) and, where live evidence exists, the live run below.

| # | Claim (site) | Verdict | Evidence | `eval:` |
|---|---|---|---|---|
| 1 | "a mid-task MEMORY.md trim invalidates the prompt caches of every concurrent/armed session" (`memory-compound/SKILL.md` rail 6) | **FALSE** — fixed | official docs above; live run L1: 15 sessions across the 2026-09-29 01:49:04 edit, 14 kept / 1 compacted (explained) / 0 invalidated | `no-invalidation`, `real-invalidation` (the probe does flag a genuine rewrite) |
| 2 | "every graphify write invalidates Claude Code's prompt cache … full re-upload" (`.gitignore:24`) | **FALSE** — fixed (reworded as file-search/context hygiene) | live run L2: 14 sessions across the graph.json write (03:15:18), 14 kept / 0 invalidated | `no-invalidation` |
| 3 | "exiting gives the relaunch a clean prompt cache" (`arm-resume.sh` self-resume note, `hop.sh` /exit banner) | **FALSE** — fixed (the real reason, avoiding two processes on one handover, stays) | live run L3: a new session's first turn is warm in 1199 of 1210 sessions | `first-turn-warm`, `first-turn-cold` |
| 4 | "himmel has never measured its own read-ratio" (`docs/token-economy.md`) | **FALSE** (stale) — updated with the measured 98.2% | live run L3 | `first-turn-warm` |
| 5 | an idle worker re-primes cold when woken (`handover-system.md` § Operator-gated wrap; `*-next-session.md` clause) | **TRUE** — the wake re-pays the prefix; "burns" is figurative, an idle session costs nothing | live run L4: 113 of 126 gaps past the TTL rewrote, 41 of 14,659 shorter gaps did | `idle-ttl-5m`, `idle-ttl-1h`, `idle-none` |
| 6 | the statusline's per-tier cache-expiry countdown | **TRUE** — the TTL model holds on both tiers | live run L4; fixtures put a 10-minute gap warm on 1h and cold on 5m | `idle-ttl-5m`, `idle-ttl-1h`, `idle-ttl-violated` |
| 7 | a cache-read collapse after a compaction or a long idle is not an external invalidation (the reading the probe applies) | **TRUE** — measured, not assumed | L1 classed 1 session `compacted`; fixtures | `compaction-lookalike`, `ttl-expiry`, `late-rewrite-unrelated`, `idle-compaction-lookalike` |
| 8 | "the 76.5% read-ratio / `<40%` = structural issue" figures (`token-economy.md`) | **UNVERIFIED** — one-tweet heuristics from another workspace; himmel's measured 98.2% neither confirms nor refutes the threshold | — | none (no fixture: a threshold from elsewhere) |
| 9 | "one extra cache write (~4k tokens) per session started or compacted after an index edit" (this doc, `SKILL.md` rail 6) | **UNVERIFIED** — an estimate from the index size, not a measured delta | — | none; an estimate, upgrade path = a probe mode that diffs first-turn `cache_creation` before/after an edit (follow-up) |
| 10 | "edits that invalidate thinking also restart the prompt cache; append-only with fixed system and tools is the cache-safe shape" (this doc) | **UNVERIFIED** — reported from the preserved-thinking docs page, not measured | — | none; reported, not measured, upgrade path = a `scripts/eval/cache-probe.sh` scenario that edits an earlier turn / the system prompt and asserts the rewrite |
| 11 | "an account switch rewrites the full prefix of running sessions" (token-maxxing guide technique 3) | **UNVERIFIED** — no account switch has been measured. L5 is a weekly subscription usage budget reset on the SAME account (not a switch): 2 live sessions kept their prefix and survived the change, 0 invalidated, 0 compacted. It rules out "any subscription-usage budget/login-adjacent event rewrites the prefix", not the per-account claim | live run L5 | `account-switch` (the probe reads a kept pair); needs a real switch to another account, re-run `invalidation --event <switch ISO>` over sessions live across it (follow-up) |

Counts: 3 TRUE, 4 FALSE (all fixed), 4 UNVERIFIED (noted, not guessed).
Unrelated caches (gh, graphify, qmd, npm, `USAGE_CACHE_TTL`,
`QMD_STALENESS_CACHE_TTL`) were ruled out: none is a prompt-cache claim.

## Live runs (2026-09-29, one project's transcripts, read-only)

| Run | Command | Result |
|---|---|---|
| L1 | `invalidation --event 1790639344` (01:49:04 CEST) | `verdict: not-invalidated kept=14 invalidated=0 compacted=1 ttl=0`, read-ratio 98.1 % over 12.3M tokens |
| L2 | `invalidation --event @<primary>/graphify-out/graph.json` | `verdict: not-invalidated kept=14 invalidated=0`, read-ratio 99.0 % |
| L3 | `first-turn` | `verdict: warm-start warm=1199 cold=11`, read-ratio 98.2 % |
| L4 | `idle-gap` | `verdict: ttl-consistent cold-expected=126 cold-rewrote=113 warm-expected=14659 warm-rewrote=41` |
| L5 | `invalidation --event 2026-10-05T16:00:00Z` (2026-10-05 weekly subscription usage budget reset at 100 %, same account, between ~15:55Z and ~16:16Z; events 15:55Z and 16:10Z give the same verdict) over the chief and worker N1182 transcripts | `verdict: not-invalidated kept=2 invalidated=0 compacted=0 ttl=0`, read-ratio 98.1 %; chief 317.5k to 319.5k read across a 2101 s gap, N1182 155k to 119k read with a 15.8k write (1605 s gap, still above half). Both sessions survived the change |

The probe reads only `usage` and timestamps; the runs put no transcript
content in the repo.

## Judge subagent TTL: predictions, baseline, ledger

**Docs facts** (<https://code.claude.com/docs/en/prompt-caching#which-ttl-each-request-gets>,
<https://code.claude.com/docs/en/sub-agents>, read 2026-10-11): a subagent gets
the 5-minute TTL even on a subscription; the 1-hour TTL is the default only
for the main conversation. A subagent file chooses its own with
`experimental:` / `cacheTtl: 1h` (Claude Code v2.1.248+, nested under
`experimental`, never top level), ignored while the subscription draws usage
credits. Precedence, first match wins: `FORCE_PROMPT_CACHING_5M=1`, the
bucket env var, the `subagentPromptCacheTtl` setting, the frontmatter
`cacheTtl`, `ENABLE_PROMPT_CACHING_1H=1`, the default. `subagentPromptCacheTtl`
stays unset so straight-through subagents keep 5 minutes. **Neither judge
agent sets `cacheTtl`: both ship on 5m** (see Scoring below). The frontmatter
key is documented here so a future ledger result can turn it on for one agent
in one line.
Multipliers (API pricing page, <https://platform.claude.com/docs/en/build-with-claude/prompt-caching#pricing>):
5-minute write 1.25×, 1-hour write 2×; the read price depends on the model:
0.05× of base input on Opus 5.5 and Sonnet 5.5, 0.025× on Fable 5.2 and Fable 5.1, 0.1× on
Haiku 5.5. Within included plan usage, a Claude subscription gives the main
session an hour and most helpers five minutes (some server-controlled helper
requests also get an hour); once usage credits begin, the main session drops to
five minutes. On an API key both default to five minutes unless you set
`promptCacheTtl` (main) or `subagentPromptCacheTtl` (helpers).

**What decides it is the idle gap, not the wall time.** Every request that
hits the cache resets the timer, so a judge that keeps calling tools never
expires either tier. Per judge, with `W` the tokens it writes in total and `P`
the context size when an idle gap `g` lands:

- 1h premium = (2 − 1.25) × `W` = 0.75 `W`, paid on every write.
- A gap `5 min < g < 60 min` on 5m re-writes `P` instead of reading it:
  (1.25 − `r`) `P` lost, with `r` the model's read multiplier above (1.2 `P`
  on Opus 5.5 and Sonnet 5.5, 1.225 `P` on Fable, 1.15 `P` on Haiku 5.5); on
  1h it costs nothing.
- A gap over 60 min expires both tiers: 1h only adds the premium.
- Break-even: 1h wins once the 5m-expiring gaps sum to (1.25 − `r`) Σ`P`ᵢ > 0.75 `W`.
  Keep the two apart: `W` counts only the writes the run makes anyway (the
  1h premium applies to those); the expiry re-writes are the gap term on the
  left, they exist only on 5m and are not part of `W`. On the 1h tier they
  become plain reads. One gap at ≥ 0.75 / (1.25 − `r`) of the run's final
  context pays for the whole premium (62.5 % on Opus and Sonnet, 61 % on
  Fable, 65 % on Haiku), two at about half that, and a gap near the start of a run (small
  `P`) does not. This is a prediction; no resumed judge has been measured yet.

### Predictions (written before the AFTER measurement)

| Pattern | Gaps | Winner | Break-even / expected effect |
|---|---|---|---|
| short paper judge (under 5 min wall, reads files, no test run) | none over 300 s | **5m** | never breaks even; 1h costs +0.75 `W`, predicted +35 to 50 % of the judge's input-token-equivalent cost |
| ~~judge that idles on a test run or CI wait over 5 min~~ | **retired 2026-10-11**: operator rule, judges never wait on CI or tests (the worker's scripts do) | 5m | pattern no longer exists; was predicted 1h at a single late gap ≥ 65 % of context |
| long escape hunt (many files, long model turns) | gaps are model generation time, rarely over 300 s | **5m** unless a model turn plus its tool call exceeds 5 min | gap between message timestamps includes generation, so it is an upper bound on idle; unobserved over 300 s in the baseline (max 144 s) |
| resumed judge (same agent messaged again after 5 to 60 min) | one gap of 300 s to 3600 s at full context | **1h** only if that gap lands at or past the break-even share of final context (61 to 65 % by model) | the one pattern that can still favour 1h; unobserved so far, so it stays a prediction |

### Baseline (2026-10-10 shift, 8 Explore judge subagents, all on 5m)

Source: the 8 `agent-*.jsonl` under the chief's `subagents/`. Rows
from `scripts/eval/judge-cache-row.sh` (usage rows deduped by message id).
Counterfactual 1h cost = 2 × `cc` + 0.1 × `cr`, valid only because no gap
passed 300 s (reads are identical on both tiers); actual 5m = 1.25 × `cc` +
0.1 × `cr`, in base-input-token equivalents.

| judge | wall s | turns | cc 5m | cc 1h | read | longest gap s | gaps > 300 s | cost 5m | cost 1h (cf.) | 1h extra |
|---|---|---|---|---|---|---|---|---|---|---|
| j2334b | 177 | 15 | 74,754 | 0 | 575,044 | 31 | 0 | 150,947 | 207,012 | +37 % |
| j2340a | 353 | 10 | 80,138 | 0 | 429,949 | 144 | 0 | 143,167 | 203,271 | +42 % |
| j2320e | 87 | 6 | 42,694 | 0 | 120,960 | 61 | 0 | 65,464 | 97,484 | +49 % |
| j2339a | 78 | 7 | 32,854 | 0 | 147,544 | 37 | 0 | 55,822 | 80,462 | +44 % |
| j2341a (trust) | 91 | 5 | 30,761 | 0 | 94,152 | 46 | 0 | 47,866 | 70,937 | +48 % |
| j2338a | 73 | 5 | 33,982 | 0 | 79,945 | 31 | 0 | 50,472 | 75,958 | +50 % |
| j2337a (trust) | 194 | 10 | 48,200 | 0 | 339,968 | 66 | 0 | 94,247 | 130,397 | +38 % |
| j2320d | 252 | 14 | 65,063 | 0 | 450,995 | 76 | 0 | 126,428 | 175,226 | +39 % |
| **total** | | | 408,446 | 0 | 2,238,557 | max 144 | 0 | 734,413 | 1,040,748 | **+42 %** |

**Scoring (re-scored 2026-10-11 after the operator's rule that judges never
wait on CI or tests).** Row 1 (short paper judge → 5m) is confirmed 8 of 8: no
judge idled past 300 s, so the 1h tier would have added 306,334 input-token
equivalents (+42 %) for nothing. The idle-on-CI row is retired, not scored: it
was the only pattern the 1h TTL was written for, and judges no longer produce
it. Of the patterns that remain, the long escape hunt is covered by the
baseline (longest gap 144 s, longest wall 353 s, so 5m held every cache hit);
the resumed judge is the one pattern that could still favour 1h and the
baseline contains none (j2325a, about 70 minutes, is not in the sample), so it
stays a prediction. **Decision: 5m matches every observed pattern, so
`judge-ro` ships without `cacheTtl` and `judge` is reverted
to match.** What ships is the read-only agent (the guard carve-out), the
"judges never wait on CI or tests" rule and this ledger recipe. Turn 1h on for
one agent only when the ledger holds n ≥ 3 resumed-judge rows that beat the
break-even.

### The ledger recipe

After each judge subagent run, append one row (judge, agent, model, TTL actually
billed, wall s, turns, cc 5m, cc 1h, read, longest gap, gaps over 300 s):

```bash
bash scripts/eval/judge-cache-row.sh --header --ledger <ledger.tsv> \
  <projects>/<proj>/<chief-session>/subagents/agent-<id>.jsonl
```

Drop `--header` after the first row. `agent` comes from the sibling
`.meta.json`, so an Explore row and a `judge-ro` row land in one
ledger. Re-decide the TTL from the ledger: score each row against the break-even
above ((1.25 − `r`) Σ`P`ᵢ over its 5m-expiring gaps vs 0.75 `W` ). Limit: the row
holds the longest gap and the count over 300 s, not each gap's context size,
so a late-vs-early gap is read from the transcript when a row is close;
upgrade path: add a per-gap context column when a judge lands within 10 % of
break-even.

### The release judge call (parked)

The model release judge is removed: the door places each request with no model call, so nothing makes this call any more. The rest of this section records the removed judge's call.

`rm-run`'s judge is not a subagent: it is a one-turn `claude -p` call in a fresh session and a fresh temp directory,
and nothing reads back what it caches. Its environment (`liveJudgeEnv` in `scripts/jira/src/commands/release.ts`)
sets `DISABLE_PROMPT_CACHING=1` (`JUDGE_CACHE.env`), whatever the caller exported, so the call writes no cache at
all. A probe through the same argument and environment builders, on a prompt of about 60,000 tokens of fresh random
text, wrote 59,868 tokens at the 1-hour tier without the variable and 0 written and 0 read with it. The measured
call of 2026-11-20 had written 394,637 tokens at the 1-hour tier and read 649, for 3.40 USD. The prompt also no
longer carries the ledger chain hashes (`mac` and `prev` of each request, operator and ruling row): they were
113,133 of 693,337 bytes of the operator rows, 16.3 percent. The API-lane judge keeps its own tier
(`HIMMEL_API_CACHE_TTL`). The native launch row records the call's tokens and its tier (`cache_ttl`), see
`docs/internals/api-lane.md`.

<a id="worker-keepalive-or-wrap"></a>

## Worker keepalive or wrap

A chief-launched worker that waits past the 1 h TTL with nothing armed pays a cold
rewrite on the next wake. Measured over 24 h on 2026-10-19 (148 workers,
`cache-probe.sh idle-gap`, verdict `ttl-consistent cold-expected=17
cold-rewrote=17`): 17 cold wakes in 7 workers, 1,854,556 tokens written, all at
gaps of 60 min or more (gaps of 30-59 min: 44, none cold). In 16 of the 17 the
worker had no wait armed; the next chief relay woke it. Waits: CI 7, another PR
5, the operator 4, `GO` 1.

The cost rule:

- A keepalive wake is one warm turn: the prefix read at 0.1×. A cold wake
  writes the prefix at 2× (1-hour tier), so **one avoided cold wake pays for
  about 20 keepalive turns**. At one turn per 50 min, that is many hours of
  keepalive.
- So **keep warm** (a background wait bounded under the TTL, re-armed on each
  wake) while the wait has an end you can name: CI, a PR about to merge, a `GO`.
- **Wrap** with a resume brief when the wait is open-ended (the operator,
  another PR, a hold with no end in sight). Holding the slot for an unknown
  time costs more than one successor's cold start.

Enforced by `scripts/hooks/guard-worker-cache-ttl.sh`, a Stop hook in the worker
profile. It refuses, once per stop, the stop of a worker that holds its queue lock
while no background task or Monitor is running. Bound:
`HIMMEL_WORKER_SESSION_CACHE_KEEPALIVE_SECS` (default 3000). Worker rule:
[`docs/handover/worker-sections/cache-keepalive.md`](../handover/worker-sections/cache-keepalive.md).
Re-measure with the `idle-gap` command below over the worker transcripts of the
24 h after it ships.

<a id="direct-api-prefix"></a>

## Direct API calls: a cached prefix

`scripts/api-lane/cache-report.mjs` groups `launches.jsonl` by kind, model and
organization. It leaves out rows whose `lane` is `native` (the parked release judge's one-turn call has no tier to advise).
On 2026-10-31 the untagged `other | sonnet` group (graphify's
claude-api shim) read 3 % over 442 runs on one organization (19.5 M tokens written,
0.6 M read) while `eval` read 91 %. Two fixes:

- **Batch (`semantic-batch.mjs submit`).** The prompts of a batch share graphify's
  fixed extraction instructions. The shared head, cut at the end of graphify's
  "Now extract ..." paragraph (never later, so source text that opens every chunk
  alike is not promoted to the system role), goes once as a `system` block with
  `cache_control` `{type: ephemeral, ttl: 1h}`
  and each chunk goes alone as the user message. A batch runs long, and the 1 h
  write (2× input) pays back once the items share it (read 0.1×, or 0.05× on
  Sonnet 5.5 and Opus 5.5). The `custom_id`
  and the hash check still cover the whole recorded text; prefix plus chunk
  rebuilds it byte for byte. It fails closed to the unsplit prompt for a lone
  prompt, no instruction boundary in the shared head, a prefix under 4000
  characters, or a prompt that is only the prefix.
  The batch cost counts a 1 h write at 2× via `usage.cache_creation`.
- **Tags.** Every `claude-api.sh` caller sets `HIMMEL_API_KIND`: `graphify` (the
  non-batch shim, whose fixed addendum now sits ahead of the chunk), `cull`
  (steering cull), `probe` (credit measurement), `eval`, `judge`, `bulk`,
  `critic`. A call without one still logs `other`.

### The non-batch graphify path

The CLI caches on block boundaries and graphify sends one text block, so reordering
alone cannot make a different chunk hit. A system prompt is its own block, shared
across calls.

- **Launcher.** `claude-api.sh` accepts `--append-system-prompt-file`, in both
  spellings, when the value is a readable regular file not starting with a dash.
  Anything else is refused, and every other dash flag stays refused.
- **Shim.** With `GRAPHIFY_API_SYSTEM_PROMPT=1` on the synchronous path
  (`GRAPHIFY_API_BATCH=0`), `semantic-update.sh` writes graphify's fixed instructions
  and the addendum to one file per run, removed when the run ends, and leaves the
  "Now extract ..." line and the chunk on stdin. A prompt without that line, or
  whose fixed text differs from the run's file, is sent whole, as it is with the
  knob unset.
- **Extraction cache.** The knob's runs keep their answers in
  `cache/semantic-r1-system`, because graphify's cache key cannot see the knob. Neither
  mode replays the other's answers, so a failed proof leaves nothing in the default
  cache.

It is off by default because it is unproven: graphify's own source records that a
system prompt once made the CLI answer conversationally, and that answer parses to
nothing. The proof needs paid calls, so no live number exists yet and the 3 % above
is still this path's reading.

Limit: opt-in until the paid quality proof. Upgrade path: flip the default once
the proof passes.

## Re-run

```bash
# the fixture suite (deterministic, no live data)
bash scripts/quiet-run.sh suite -- bash scripts/eval/test-cache-probe.sh

# a live check: did <event> invalidate running sessions' prompt cache?
bash scripts/eval/cache-probe.sh invalidation --event @<file whose mtime is the event> \
  ~/.claude/projects/<project-dir>/*.jsonl
bash scripts/eval/cache-probe.sh first-turn ~/.claude/projects/<project-dir>/*.jsonl
bash scripts/eval/cache-probe.sh idle-gap   ~/.claude/projects/<project-dir>/*.jsonl
```

Exit codes: `invalidation` 0 not-invalidated / 1 invalidated / 2 inconclusive;
`idle-gap` 0 ttl-consistent / 1 ttl-inconsistent / 2 inconclusive;
`first-turn` 0 warm-start / 1 cold-start / 2 no sessions; 64 usage error.

## Adding a claim's check

A new claim's check is one fixture directory
(`scripts/eval/fixtures/cache-probe/<scenario>/*.jsonl`, synthetic token counts
only) plus one `scenario <name> <verdict> <rc> <mode args>` line in
`test-cache-probe.sh`, plus a row in the table above naming it in `eval:`.
A fix to a cache claim without a named scenario is not done.

## Limits

The rewrite and compaction thresholds are fixed (read < 0.5× the
previous turn, create > read, context drop > 25 %), chosen to separate the
fixtures and the 2026-09-29 measurements; upgrade path: make them flags when a
real run lands within 10 % of one. `invalidation` judges only the first
transition after the event (a prefix change shows on the next turn; a later
rewrite is unrelated). Timestamps are whole seconds. A helper call that never
reaches the transcript is invisible to the probe.

- One TTL tier per session: any 1-hour write in a file sets 3600 s
  for every gap in it, inferred from `usage`, not from the request. A session
  that mixes tiers can have a 5-minute expiry read as `invalidated` (or a
  `warm` idle gap that rewrote), so the error is toward over-flagging, never
  toward hiding an invalidation; upgrade path: take the tier from the last
  write turn before each pair (follow-up).
- A rewrite is a read that falls below half the previous turn's with more
  created than read. A partial-prefix invalidation that keeps at least half the
  prior read (a late edit in a long history) reads as `kept`; the probe can rule
  out a full-prefix rewrite, not a partial one. A `MEMORY.md` change sits in the
  first message, so a real invalidation of it would drop the read far below half.
- `read-ratio:` is cache_read over all input tokens for every counted turn of
  every file given, in every mode; in `first-turn` it is not the first turn's
  ratio (the `warm=`/`cold=` counts are).
