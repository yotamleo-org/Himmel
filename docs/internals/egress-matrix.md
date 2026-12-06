# Data-egress matrix

**Source of truth: [`scripts/guardrails/egress-matrix.json`](../../scripts/guardrails/egress-matrix.json).**
One owned corpus × provider × purpose policy that every egress-enforcing
surface reads, replacing per-tool hard-coded policy. It exists because four
ad-hoc egress decisions (ollama-only → DeepSeek override → GLM-Clippings
exception → Alibaba embeddings) accumulated across four documents with no
single owner, producing a live contradiction (the graphify fence as
specced denied Alibaba for luna content, while the embedding pilot sent luna
content to Alibaba for embeddings). *(That contradiction is now moot: DeepSeek
and Alibaba were de-listed entirely — see the provider-policy note in
Semantics.)*

## Semantics

- **Evaluation:** first-match-wins over `rules`, `*` wildcards, then
  `default` (which is `deny` — fail-closed).
- **Verdicts:** `allow` · `allow+log` (must append a ledger line) ·
  `conditional` (allow only while the rule's `condition` holds; a row carrying
  `grant` is permitted only when the station switch it names is set, resolved
  to `allow+log` or `deny` by `evaluateOnStation` while `evaluate()` and the
  CLI keep returning `conditional`, and its ledger line omits the path and
  carries no content) · `deny` ·
  `pending-operator` (**evaluates as deny**; a named operator decision flips
  the cell via a one-line PR on the JSON).
- **Reference implementation:** the `evaluate()` function in
  [`scripts/guardrails/test-egress-matrix.mjs`](../../scripts/guardrails/test-egress-matrix.mjs)
  — consumers in other languages copy those semantics.
- **Load-bearing nuance:** embedding, rerank, and vision-embedding send FULL
  content (text or images) to the provider. An "embedding lane" is content
  egress, not metadata egress, and is gated accordingly.
- **enrichment** is content egress like extraction — full note
  bodies leave the machine, plus the vault-wide top-200 tag vocabulary (tag
  names only, derived from all vault markdown) sent with each request as the
  allowed-tags list. Its `luna-personal × deepseek` cell was ratified 2026-07-10
  then **REVERSED 2026-07-22: now `deny`** — DeepSeek
  de-listed (bad results). The GLM enrichment cell that replaced it
  (`luna-personal × zai-glm × enrichment`) was itself **REVERSED
  2026-08-29: now `deny`** — see the GLM de-listing below. No
  sanctioned CN enrichment lane remains; `enrich-chat-notes.py` ships
  `--provider claude`.
- **`luna-personal × zai-glm × extraction`** was **ratified 2026-07-17**
  (operator) as `allow+log`, and **REVERSED 2026-08-29:
  now `deny`** — the GLM lane was dropped (below). The
  ratification reasoning is kept here because the matrix records *why a vendor
  was ever permitted*, not only its current verdict; read the rest of this
  bullet as history. **This WIDENS the permitted provider
  set** — full luna non-Clippings note bodies may now leave the machine to a
  second, additional vendor (Z.ai) that could not receive them before. What it
  does *not* change is the corpus, purpose, region (CN), or content scope: those
  are identical to the 2026-07-05 DeepSeek extraction override it sits beside, so
  the *kind* of exposure is unchanged even though the *number of vendors holding
  it* goes from one to two. Both facts matter to a privacy review; neither
  cancels the other. Ratified because a measured
  A/B on an identical corpus put glm-5.2 ahead of the incumbent on every axis
  (link recall 63–79% vs DeepSeek's 26%, file coverage 100% vs 95%) at
  flat-rate Coding-Plan cost, against $3.14 per full-vault DeepSeek run — the
  vault was paying for the weaker backend purely because the matrix had no GLM
  cell. Scope is deliberately narrow:
  - `luna-personal × zai-glm × inference` stayed **deny** — extraction only,
    and it still denies by *default* (the GLM de-listing added explicit deny rows only
    for the four cells that were open, it did not invent new rows).
  - `salus × * × *` stays **deny, hard**. Ahead of it sit the conditional rows (`salus × local-ollama × *`, `salus × ollama-cloud × extraction`, and the three decision 1866 station-granted Google inference rows `salus × google-gemini-api|google-gemini-batch|google-colab × inference` behind `egress.google_private_corpora_ok`) plus the six plain `allow` inference carve-outs: `salus × openai-codex × inference` (operator ruling 2026-10-08), `salus × google-antigravity × inference` (operator ruling 2026-11-23, Decision 1259; interactive Antigravity/agy via Google trusted route, distinct from hard-denied API-key `google-gemini`) and, from decision 1375 R2 (operator ruling 2026-11-26: gemini, cursor, x, copilot, anthropic, openai), `salus × anthropic × inference`, `salus × cursor × inference`, `salus × grok-harness × inference` and `salus × copilot-cli × inference`. The Grok harness id is `grok-harness`, not `grok`, because hermes resolves `--provider grok` to its xai provider; `xai-grokbot` stays hard-denied. These rows open the egress fence only.
  - **Not a default.** `refresh-graph-map.sh` keeps `BACKEND=claude-cli`
    (the claude-only adopter story). GLM is a per-run opt-in for an
    operator who has a Coding Plan; an adopter without one is never expected to
    have it.
- **Provider policy — dedicated API and Colab routes (decision 1865,
  2026-12-01).** `google-gemini-api`, `google-gemini-batch`, `openai-api` and
  `google-colab` each have one explicit `himmel-code × inference` allow cell.
  Batch and eval are ways of running inference on the same public code:
  callers evaluate those operations with purpose `inference`. They are not
  new purpose IDs, and the evaluator does not translate literal `batch` or
  `eval` inputs. Those unknown purpose strings are denied. Extraction, training and
  fine-tuning are not inference and stay closed on all four routes, except the
  single Decision 1945 cell `himmel-code × google-colab × training` (below).
  Each allow is followed by a same-provider, `himmel-code`-only fallback deny
  before the existing public-code wildcard. Every other or unknown purpose
  is therefore denied for these four IDs; the global wildcard is unchanged.
  On `openai-api`, every other corpus stays denied, including `salus`,
  `voice-audio`, `gmail`, `adopter-repo`, `handover-state` and both `luna-*`
  corpora. On `google-gemini-api`, `google-gemini-batch` and `google-colab`,
  `adopter-repo`, `handover-state` and both `luna-*` corpora stay denied, while
  `salus` (`inference`), `gmail` (`inference`) and `voice-audio` (`stt` and
  `inference`) are conditional on the station switch
  `egress.google_private_corpora_ok` (decision 1866, below; shipped default
  denied). The legacy `google-gemini` hard deny and the separate harness
  permissions are unchanged. Colab is hosted egress even when it runs a
  locally installed model.

  This is public-code policy unless the station switch below is set. It does
  not establish that private ledger content is public or authorize exporting
  it. Sender checks, credit and Batch reservation handling, account limits,
  remote-file cleanup and live receipts remain separate work; these matrix
  cells do not provision keys, start sessions or prove that a launcher enforces
  the policy.
- **Provider policy — Colab classifier training (Decision 1945, 2026-12-05).**
  `training` is a registered purpose, and one plain `allow` cell,
  `himmel-code × google-colab × training`, sits between the decision 1865
  inference allow and the `himmel-code × google-colab × *` fallback deny. The
  CR review ledger corpus is `himmel-code` (public repo rulings only). The
  change is exactly one cell, deny to allow; every other corpus, provider and
  purpose, including fine-tuning and extraction on Colab, keeps its verdict.
  The matrix grants the route only: the CR exporter must still enforce the
  per-claim secret scan and the published-commit check before any claim leaves
  the machine.
- **Provider policy — Google private corpora behind a station opt-in (decision
  1866, 2026-12-01).** Fifteen exact triples carry `"verdict": "conditional"`
  and `"grant": "egress.google_private_corpora_ok"`: `salus × inference` on
  `google-gemini-api`, `google-gemini-batch` and `google-colab` (3 rows);
  `gmail × inference` on `google-antigravity`, `google-gemini-api`,
  `google-gemini-batch` and `google-colab` (4 rows); and `voice-audio × stt`
  and `voice-audio × inference` on `google-antigravity`, `google-gemini-api`,
  `google-gemini-batch` and `google-colab` (8 rows). All 15 ship **denied** by
  default and open only when `egress.google_private_corpora_ok` is the JSON
  literal `true` in `<passwd-home>/.himmel/config.json` (see *Google private
  corpora station opt-in* below for trust root, ledger duty, retention and the
  per-account Q1 check). `salus × google-antigravity × inference` stays a plain
  `allow` (decision 1259, without the switch), and `openai-api` and
  `google-gemini` stay denied on all three corpora with and without the switch.
- **Provider policy — T3 provider parity (operator ruling
  2026-11-28).** `google-antigravity`, `openai-codex`, `copilot-cli`, `cursor` (Grok Build)
  and `grok-harness` get the **same verdict as `anthropic` on every corpus and
  purpose**, so a worker on any of them runs a normal himmel task inside T3
  Code. Operator ruling, verbatim: "yes everywhree, and this should be true for
  all provides that are: agy, claude, copilot, cursor, grok, gpt", then, correcting
  an inference-only reading: "no, i want all of the provider above to be able to
  run full himmel inside t3code". It widens decisions 1259 and 1375 R2, which
  had opened these providers for inference only. The new cells, each an explicit
  `allow` over purpose `*`:

  | Corpus | Providers | Before | After |
  |---|---|---|---|
  | `himmel-code` | `google-antigravity` | inference allow, every other purpose deny | allow |
  | `handover-state` | `google-antigravity` | inference allow only | allow |
  | `handover-state` | `openai-codex` | inference conditional (brief-scoped) | allow |
  | `handover-state` | `copilot-cli`, `cursor`, `grok-harness` | default deny | allow (new row each) |
  | `luna-clippings`, `luna-personal` | `google-antigravity`, `openai-codex` | inference allow only | allow |
  | `luna-clippings`, `luna-personal` | `copilot-cli`, `cursor`, `grok-harness` | default deny | allow (new row each) |

  Unchanged, and re-asserted by `test-egress-matrix.mjs`: `salus` stays
  inference-only behind its hard wildcard for all six, `google-gemini` stays
  hard-denied, and `openai-chatgpt` and `xai-grokbot` (external assistants, not
  T3 workers) keep only their `luna-mcp-read` rows. Under decision 1866,
  `google-antigravity` leaves parity in three cells — `gmail × inference`,
  `voice-audio × stt` and `voice-audio × inference` — which are conditional on
  the station switch `egress.google_private_corpora_ok` (denied by default, and
  still seen as `conditional` by existing readers such as `route.mjs`); for the
  other five (`anthropic`, `openai-codex`, `copilot-cli`, `cursor`,
  `grok-harness`), `voice-audio` stays hard-denied and `gmail` stays denied.
  `adopter-repo × extraction` is **deferred**: `anthropic` is
  conditional there (decision 780 A1), the five stay `deny`, and the parity row in
  the suite exempts that cell alongside Antigravity's three decision 1866 cells.
  The parity row asserts every other corpus and purpose equal to `anthropic`'s
  verdict. These rows open the egress fence only.
- **Provider policy — DeepSeek + Alibaba de-listed (2026-07-22).**
  The sanctioned provider set for vault/handover egress is **GLM (zai-glm) +
  Claude (anthropic) + Codex (openai-codex)**. DeepSeek and Alibaba were dropped
  (bad results, operator judgment): every DeepSeek vault/handover extraction and
  enrichment cell (the 2026-07-05 extraction override, enrichment; the
  station opt-in inference cells behind `HIMMEL_DEEPSEEK_INFERENCE_OK=1` stay
  conditional)
  and every Alibaba cell (the five embedding/rerank pilot cells + the
  brief-scoped `handover-state × alibaba × inference` cell) is now explicit
  `deny`. Both providers stay **allow on `himmel-code`** via its `* ×` wildcard
  — the de-listing is about *private-content* egress, not public code, so
  `hard:true` is NOT used (that stays reserved for salus + gemini-keys-unset).
  The reversal is legible (each cell's `why` records it) and reversible (a
  future operator decision could re-add a cell). Salus PHI egress is untouched.
- **Provider policy — GLM (zai-glm) de-listed (2026-08-29).**
  The GLM lane was resolved as **DROP** (Coding Plan auto-renew
  cancelled 2026-08-12; the plan lapsed 2026-08-17) but its reversal branch
  never landed, leaving four cells live for 12 days. They are now explicit
  `deny` on the same pattern as the DeepSeek/Alibaba de-listing: `luna-personal × zai-glm ×
  extraction`, `luna-personal × zai-glm × enrichment`,
  `luna-clippings × zai-glm × extraction` (the narrow G2.3
  ladder exception) and `handover-state × zai-glm × inference` (the
  brief-scoped worker cell). *(At the time, Kimi (`moonshot`)
  was adopted as the replacement CN extraction lane — see the kimi/moonshot
  retirement bullet below for why that no longer holds.)* Resist the urge to
  compress what remains into one provider list: the matrix is keyed by corpus
  x provider x **purpose**, and after this reversal no provider is broadly
  authorized across both corpora. Cell by cell, what stayed open at the time
  was: `luna-personal` and `luna-clippings` **extraction** — `moonshot`
  (allow+log, since retired) plus `anthropic`/`local-ollama`; **enrichment**
  on either corpus — `anthropic`/`local-ollama` only, no CN lane at all;
  `handover-state` **inference** — `openai-codex` (conditional, brief-scoped)
  and `openrouter` plus `anthropic`/`local-ollama`. Kimi held
  NO handover-state cell and no enrichment cell; Codex holds NO vault cell.
  This was a *record-integrity* fix, not an incident: nothing routed to GLM —
  no GLM lane appears in `scripts/lanes/resolve.mjs` — but a live `allow+log`
  cell is exactly what a later worker would cite as pre-existing authorization.
  As with DeepSeek/Alibaba the rows
  are `deny`, **not deleted** (a deleted row falls through to `default: deny`
  and loses the history), **not `hard`**, and `himmel-code × zai-glm` stays
  **allow** via the wildcard — public code, not private content; the
  `refresh-graph-map.sh` remap that once served it is removed.
  Consumer sweep: `graphify-fence.sh` loses the `luna-clippings × zai-glm`
  conditional branch and its `GRAPHIFY_CLIPPINGS_GLM_OK` opt-in (the cell it
  opened is now deny, so the flag opened nothing); `enrich-chat-notes.py`
  keeps its `glm` provider entry but its egress gate now refuses it, exactly
  as it already refuses `deepseek`.
- **Provider policy — kimi/moonshot retired (operator ruling
  2026-08-24/2026-09-15: there is no kimi backend).** Unlike the
  DeepSeek/Alibaba/GLM de-listings above, the `moonshot` provider entry and
  its two `allow+log` rows (`luna-personal × moonshot × extraction`,
  `luna-clippings × moonshot × extraction`) are **DELETED outright, not
  reversed to explicit deny** — the operator retired the backend itself, not
  just its egress authorization, and kimi was never de-listed for bad results
  the way DeepSeek/Alibaba/GLM were, so there is no "why a vendor was ever
  permitted" history worth preserving as a live row. `moonshot` now falls
  through to `default: deny` exactly like any other unclassified provider.
  **No sanctioned CN/cloud extraction lane remains** for `luna-personal` or
  `luna-clippings` — `anthropic` (the operating substrate) is the only live
  allow cell either corpus has for extraction, and it is a plain `allow`, not
  `allow+log`. `graphmap-cadence.sh`'s weekly semantic refresh reverts to
  `BACKEND="claude-cli"` (its earlier default), drawing
  the operator's own interactive 5h/weekly subscription usage budget — gated by `usage-preflight.sh`
  inside `refresh-graph-map.sh`, not by this matrix. `graphify-fence.sh` drops
  `_map_kimi_endpoint` and its `kimi -> moonshot` mapping entirely;
  `--backend kimi` now hits the same undeclared-literal-provider fail-closed
  path any other unrecognized backend name does.

## Corpus resolution (shared primitives, not new ones)

Corpus membership resolves through the SAME primitives the live guards
already use: `.salus` root markers and the
`~/.config/claude-glm/{phi-roots,egress-denylist}` list files
(`scripts/telegram/phi-egress-guard.ts` — renamed from `glm-guard.ts` — and `scripts/hermes/assets/parity_guard.py`),
plus vault/state roots from env or config — never hardcoded absolute paths.
The matrix defines *policy*; membership resolution stays with the guards.

**The neutral dir: no guard reads it yet.** The old path above
stays authoritative: every guard reads it and none reads `~/.config/himmel/phi/`
until a later change re-points them. No PHI list leaves the old path, and no action
is needed until then. Removing or moving an old list drops its roots from every
guard. A root listed only under the neutral dir is **not enforced**, so
`himmel-doctor` C27 reports it as a FAIL, with a count and never the entries.
`_guard_phi_decision` in `scripts/guardrails/phi-egress-lib.sh` is a union where
a list under either dir counts and an unreadable dir denies, but only its own
tests call it so far, and that change settles its open cases before any guard
does.

List files are read line by line with surrounding whitespace (and a CRLF `\r`)
trimmed and whole-line `#` comments skipped — in `graphify-fence.sh`
(`_under_any_list`), its `graph-refresh.sh` twin, and `refresh-graph-map.sh`'s
`_corpus_is_salus_root` alike. A line that trims to nothing is
skipped, never compared (an empty root would prefix-match every path).

## Staged-copy corpus declaration (`.graphify-corpus`)

The 621/622 plan runs extraction on scratchpad **copies** of corpus content,
never live vaults — but a copy classifies as nothing, so an undeclared copy is
denied unconditionally. A `.graphify-corpus` marker file at or above the target
declares the copy's **origin** corpus: its first line, trimmed, must be one of
`salus` · `luna-personal` · `luna-clippings` · `handover-state` · `himmel-code`
(anything else, or an unreadable marker, is a fail-closed **deny**). Precedence
is strict: `.salus`/PHI roots and the real luna/handover/himmel roots BOTH beat
the marker (a marker inside a real vault can never relax classification); the
marker is consulted **only** for otherwise-unclassifiable paths. Because a copy
is origin-blind, mis-declaration is possible and accepted — the load-bearing PHI
guard stays `parity_guard` / the file-tool fence, not this command-text guard.
As a backstop, any marker-derived invocation **always** appends a ledger line
on every allow-family verdict (`allow` / `allow+log` / `conditional` — a deny
already blocks the egress), carrying `"declared":true`, even on a plain `allow`
cell, so a mis-declared marker cannot also dodge the audit trail. The marker is
consulted **only when a luna root is configured** (`LUNA_VAULT` /
`LUNA_VAULT_PATH` non-empty): the real-root-beats-marker guarantee depends on
the fence seeing the real roots, so with no luna root the marker is inert and
staged copies stay unclassifiable → deny. `graphify-fence.sh` also normalizes
MSYS-form paths (`/c/…` → `c:/…`) for its **lexical** root comparisons (the
filesystem marker walks use the original path form) so Windows Git-Bash
candidates and the Bash tool's always-MSYS `$PWD` match the drive-lettered
corpus roots.

### `.graphify-backend` file-declared backend

`graphify update` (and other LLM-free subcommands) take no `--backend` on the
CLI, so a non-himmel corpus needs a declared provider from elsewhere to
satisfy the fence's no-backend policy. `GRAPHIFY_DECLARED_BACKEND`
covers this, but it is launching-shell-only by design — a per-call `VAR=x`
prefix or an in-session `export` never reaches the PreToolUse hook process —
so an in-session or headless `graphify update` run could never satisfy it
without a session restart. A `.graphify-backend` file in the **exact same
directory** as the `.graphify-corpus` marker (not any other ancestor
directory) is a second, per-run way to supply the same declaration:
single-line, trimmed, non-empty, safe-charset (`[A-Za-z0-9._-]+`) backend
name; empty, multiline, unreadable, or invalid content is a fail-closed
**deny**, same as an invalid `.graphify-corpus` marker. Precedence:
`GRAPHIFY_DECLARED_BACKEND` wins when set; the file is consulted only when the
env var is unset. Scoped identically to the env var (LLM-free subcommand +
non-himmel corpus only). The file's value flows through the same matrix eval
as a real `--backend` token — not a bypass — and any declared-backend
substitution (env or file) **always** leaves a ledger line on every
allow-family verdict — even a plain `allow` matrix cell on a real
(non-marker) root — carrying a `declared_backend_source` field (`"env"` or
`"file"`) so audits can tell the two paths apart and no declaration-reached
run goes unrecorded. **All-dirs-must-agree:**
when one invocation carries multiple marker-derived targets, every
`.graphify-corpus` marker directory is consulted (not only the
rank-winning target's — equal-rank argument ordering must not pick which
declaration gets read): each dir must carry a valid `.graphify-backend` and
all files must declare the same value; a missing, unreadable, or invalid
file in any dir, or two differing values, is a fail-closed **deny**
regardless of argument order. **Staged-only:** file declarations are honored
only when *every* classified target in the invocation is a marker-declared
staged copy — any target that classifies via a real configured root disables
the file path outright (a staged copy's declaration must not vouch for a
real vault path listed beside it); mixed staged+real invocations need
`--backend` or the launching-shell env var.

## Direct-eval mode (`--eval`)

The fence is wired only as a PreToolUse hook, which never sees graphify calls a
script makes itself (cron/at). Non-hook callers — currently
`scripts/graphify/refresh-graph-map.sh`, before both of its graphify
dispatches — run the same evaluation directly instead of keeping a private
copy of the provider map, matrix eval and ledger:

```text
graphify-fence.sh --eval <corpus> <backend> <abs-target> <tool-label>
```

Exit 0 = allow (ledger written where the verdict requires it); exit 2 = deny,
reason on stderr. The verdict is exactly what an agent-typed invocation of the
same corpus × provider gets from the matrix.

- **Validation (fail-closed, exit 2):** `<corpus>` must be one of the six
  classes (`salus`, `luna-personal`, `luna-clippings`, `handover-state`,
  `himmel-code`, `adopter-repo`); `<backend>` and `<tool-label>` must match `[A-Za-z0-9._-]+`
  (they land in the ledger JSON unescaped, so the charset is the escaping);
  `<abs-target>` must be an absolute path. Any operand count other than four
  after `--eval` exits 2 — a malformed direct call is never let fall through to
  hook-mode parsing, where a bare `--eval` is not a graphify clause and would
  exit 0.
- **Class tightening:** `<corpus>` is the caller's *asserted* class, a
  declaration. The fence also classifies `<abs-target>` by path (`.salus`
  markers, the PHI root lists, configured real roots) and the more restrictive
  of the two wins — classification can only tighten the asserted class, never
  relax it.
- **Ledger:** allow-family lines go to the same ledger file as hook mode, with
  `tool=<tool-label>`, `"declared":true` (the asserted class is a declaration,
  like a `.graphify-corpus` marker) and `"purpose":"extraction"`. Hook-mode
  lines keep `tool=graphify` and carry no `purpose` field.

This section documents the contract only. It deliberately restates no matrix
verdicts — `scripts/guardrails/egress-matrix.json` is authoritative.

## The adopter-repo class and the classify verb

`adopter-repo` (decision 780 A1) is a user's **own** git repository,
named in `graphify.choices.corpora` of `~/.himmel/config.json`. Its one open cell
is `anthropic × extraction`, **conditional** on the root being listed
(`scripts/himmelctl/lib/graph-choices.js listed <root>` exits 0); every other
provider and purpose denies, the `ollama-cloud` wildcard included. What leaves
the machine on that cell is the repo's markdown files, uncommitted ones included,
with no secret scan on the path; code stays in the free local AST.

- **Only `--eval` names the class.** A `.graphify-corpus` marker cannot declare
  `adopter-repo` (the marker list is unchanged), so the hook path is not widened.
- **`--eval adopter-repo` does not look below the root.** The refusal of a root
  that holds another class is the classifier's job, below.

```text
graphify-fence.sh --classify <abs-target>   -> the strongest class at, above or below the root, or nothing; exit 0; no ledger
graphify-classify.sh <abs-target>           -> the same, read against the configured vault and handover state
```

- **At or above the root:** the fence's usual classification (`.salus`, the PHI
  root lists, the configured vault, the handover state, the himmel checkout, a
  staging marker) plus an `.obsidian` marker, which marks an Obsidian vault and
  names `luna-personal`.
- **Below the root:** a `.salus` or `.obsidian` anywhere under it, an entry of
  `phi-roots` or `egress-denylist` under it, the configured vault under it, or the
  himmel checkout under it. A
  subtree holding PHI would otherwise pass, because the semantic pass has no PHI
  skip. An inline `handovers/` folder below the root is **not** a class (A8).
- **Fail-closed:** an unreadable PHI list, a bad marker or a subtree that cannot
  be read through exits 2, and the caller treats any non-zero exit as a refusal.
- **The wrapper** clears the caller's `LUNA_VAULT`, `LUNA_VAULT_PATH` and
  `HANDOVER_DIR` and loads the configured values through `scripts/lib/load-dotenv.sh`
  (`himmel.conf`, then `.env`), because the fence reads `LUNA_VAULT` before
  `LUNA_VAULT_PATH` and a live value elsewhere would mask the configured vault.
  An `.env` that exists but cannot be read exits 2: `load_dotenv` returns 0 on
  every path, so the wrapper checks readability itself.
- **Consumer:** the choice store's `root-check` refuses a root when the wrapper
  names a class or exits non-zero.

## Salus ollama-cloud opt-in and its trust root

The one persisted opt-in that lets the fence send a salus (PHI) corpus to
ollama-cloud is `graphify.salus_ollama_cloud_ok` in `$HOME/.himmel/config.json`.
Granting it is an operator call. Defense in depth around it:

- **Symlink refusal.** The fence ignores the opt-in (treats it as not granted)
  when `$HOME/.himmel` or `$HOME/.himmel/config.json` is a symlink — a link to
  a file elsewhere that holds `true` is not an operator grant.
- **Write guard (a soft block).** `scripts/hooks/block-himmel-config-writes.sh`
  denies tool-driven writes to that file (file tools, and Bash commands that
  name it other than plain reads). It is text matching, not a sandbox; its
  header lists what it cannot see. It is wired in the Bash and
  Edit/Write chains of `.claude/settings.json` and `.codex/hooks.json`, so the
  symlink refusal and this write guard are both live layers.
- **`$HOME` is the trust root**, in hook mode and in `--eval` mode alike. The
  fence reads the caller's `$HOME` and does not pin the passwd-database home; a
  caller that controls its own `$HOME` controls the opt-in. That is by decision,
  pinned by a test row, not an oversight.
- **Loopback** means exactly `localhost`, `127.0.0.1` and `[::1]`. Other
  `127.x` addresses and `0.0.0.0` are not loopback for the fence and are
  refused fail-closed; widening the set is a matrix-review change, not a
  config one.
- **Cloud-model detection** is a name heuristic: surrounding whitespace is
  trimmed and a `:latest` suffix ignored before testing `*-cloud` / `*:cloud`.
  A local alias of a cloud model (made with `ollama cp`) is not detected —
  the upgrade path is asking the daemon (`ollama show`) for the remote host.

## Google private corpora station opt-in (`egress.google_private_corpora_ok`)

Decision 1866 (2026-12-01) adds one station opt-in switch,
`egress.google_private_corpora_ok`, stored in the single file
`<passwd-home>/.himmel/config.json`. Its shipped default is **denied** (absent
or `false` denies all 15 cells):

- **The 15 cells** (each `"verdict": "conditional"` with
  `"grant": "egress.google_private_corpora_ok"`, placed directly above its
  corpus wildcard deny):
  - `salus × inference` on `google-gemini-api`, `google-gemini-batch`,
    `google-colab` (3 cells; `salus × google-antigravity × inference` stays a
    plain `allow` under decision 1259 without the switch).
  - `gmail × inference` on `google-antigravity`, `google-gemini-api`,
    `google-gemini-batch`, `google-colab` (4 cells).
  - `voice-audio × stt` and `voice-audio × inference` on `google-antigravity`,
    `google-gemini-api`, `google-gemini-batch`, `google-colab` (8 cells).
  - `openai-api` and `google-gemini` stay denied on `salus`, `gmail` and
    `voice-audio` with and without the switch; `extraction`, `embedding`,
    training and unknown purpose strings (`batch`, `eval`) stay denied.
- **Evaluator contract and trust root.** `evaluate()` and the
  `egress-matrix-eval.mjs` CLI do not read the settings file and keep returning
  `conditional` for the 15 cells, so existing readers (`graphify-fence.sh`,
  `hermes/egress-gate.sh`, `lanes/route.mjs`, `qmd-jina-gate.mjs`,
  `peer-bridge/egress.ts`, `luna-mcp`, `claude-lane.sh`) stay closed.
  `evaluateOnStation(matrix, corpus, provider, purpose, home?)` defaults `home`
  to the account's user-database home (`os.userInfo().homedir`), with **no**
  `HOME` or `HIMMEL_CONFIG_DIR` environment override. The grant holds only when
  `home` is a non-empty absolute path without NUL bytes, neither
  `<home>/.himmel` nor `<home>/.himmel/config.json` is a symlink, `config.json`
  is a regular readable file of at most 4 MiB (`MAX_CONFIG_BYTES`) that parses
  as a JSON object, and `egress.google_private_corpora_ok` is the JSON literal
  `true`; then `evaluateOnStation` returns `allow+log`, and anything else
  returns `deny` (naming `<home>/.himmel/config.json` whenever `home` is a
  non-empty absolute path without NUL bytes, or an invalid-home note when no
  config path can be formed). Keeping `<passwd-home>`, `.himmel` and
  `config.json` non-writable by other users is an OS file-permission
  prerequisite (matching `_salus_ollama_cloud_optin`: the evaluator does not
  inspect ownership or mode bits). Any other `grant` value
  on a conditional row returns `deny`. `stationHome(env, baseUrl, passwdHome?)`
  returns `env.HOME` only when `baseUrl` matches the anchored loopback test
  seam `http://127.0.0.1:<port>` with a plain path (no userinfo, query or
  fragment), and `passwdHome` otherwise. `scripts/himmelctl/lib/graph-choices.js`
  includes `egress.google_private_corpora_ok` in `CONSENT_KEYS` so a backup
  restore names the consent value it would bring back.
- **Ledger duty.** On `allow+log`, a sender that permits on the grant must
  append one JSONL ledger line before sending (or refuse if the append fails),
  and that line omits file paths and carries no prompt or corpus content.
- **Retention.** Turning `egress.google_private_corpora_ok` off makes
  subsequent `evaluateOnStation` calls return `deny` (stopping subsequent
  sends, without aborting a send already past evaluation); it cannot recall
  content Google already holds, and provider retention follows each Google
  account's own terms, which himmel does not read.
- **Google data-use setting (decision 1907).** **Turn “Use my data to
  improve products” off on each Google account himmel will use before you set
  `egress.google_private_corpora_ok` to `true`.** If you leave it on, Google
  may use the private data you send through that account to improve its
  products.

## Consumers

| Surface | What it reads |
|---|---|
| `scripts/guardrails/graphify-fence.sh` | maps graphify `--backend` → provider, target path → corpus, purpose = `extraction`; verdict via `scripts/guardrails/egress-matrix-eval.mjs` (the reference semantics as a CLI); wired as the narrow `block-graphify-egress` PreToolUse hook |
| `parity_guard.py` PHI/egress fence | the `salus` row (hard deny) — already enforced; the matrix documents the policy it implements |
| `phi-egress-guard.ts` (renamed from `glm-guard.ts`) | same `salus`/denylist row |
| `scripts/hermes/egress-gate.sh` — the Hermes dispatch sanctioned script (`invoke.sh`, which `dispatch-trusted.sh` execs) | target = the `--prompt-file` path → corpus (`salus` / `luna-personal` / `luna-clippings` / `handover-state`), `--provider` → provider (required for a gated corpus), purpose = `inference`; verdict via `egress-matrix-eval.mjs`. Refuses with rc 4 before hermes spawns; `conditional` is honored only for `handover-state × openai-codex` (brief-scoped: exactly ONE regular file per dispatch — a directory / non-regular path, or a path under the handover root that resolves outside it, is refused), every other conditional cell fails closed. Permitted gated dispatches append `~/.himmel/hermes-egress.jsonl` (resolved path + byte size + sha256 of the dispatched snapshot — the "chokepoint audit is the ledger"). `invoke.sh` dispatches an immutable private mode-0600 snapshot the gate copied into a private directory it creates itself (`mktemp -d`, mode 0700, holding a 0600 file written exclusively under umask 077; the caller passes no destination and removes the directory on every exit path, so the gated bytes never sit in a caller-chosen or umask-perm file and the prompt is never opened for writing; the file identity and the resolved path are re-checked around the copy; a change detected there, or any copy/stat error, refuses), never the gated path again — so a swap or symlink retarget after the copy cannot change what hermes reads. Residual window a shell cannot close: a same-inode in-place edit before the copy, a swap undone before the post-copy checks, or a plain-file replacement landing before the first identity read is not detected. Public-code prompts are not gated, so `qwen`/`alibaba` stays a valid `--model` for `himmel-code` work. Limit: text/stdin prompts carry no path and are not classified |
| `marketplace/plugins/himmel-ops/hooks/block-agent-native-egress.sh` | the `salus` × `builder-io` row (hard deny): refuses an `mcp__*agent-native*` call (the hosted Builder.io MCP that `builder-visual@himmel` registers) when the session cwd, its git toplevel or remotes, a `.salus` marker or a phi-roots/egress-denylist root marks salus, or the tool payload names salus. Plugin-shipped so it also fires in a salus session; it does not read the matrix at runtime, and `test-egress-matrix.mjs` pins the row |
| `marketplace/plugins/himmel-ops/hooks/phi-read-mark.sh` (plugin lane; `scripts/hooks/phi-read-mark.sh` is the byte-identical Codex-lane copy) and `scripts/peer-bridge/tell.ts` | the refusal side of the `chief-tell` row: a PostToolUse and PostToolUseFailure hook writes `~/.himmel/phi-taint/<session_id>` when a Read, NotebookRead, Grep or Glob path, or an absolute-path word in a Bash or Monitor command (the text split both as a shell reads quotes and backslashes and on every quote and punctuation character, as given and with backslash-newlines removed; a command holding `$'...'` or `$"..."` marks outright), has a `.salus` or `.salus-profile` marker at or above it (raw or canonical) or `_guard_phi_decision` calls it listed or unreadable, and `tell.ts` refuses a marked session with `refused: phi-root` before it reads its arguments or writes anything. The Read-family path is exact; the Bash and Monitor path is a command-text match, so a path built at run time (a variable, a glob, a `cd` then a relative name) still escapes it. It narrows the residual of the transcript scan and is not a boundary. Fail direction is toward the mark: a missing lib beside the hook, or more than 256 path words, marks. The plugin carries a comment-stripped copy of `scripts/guardrails/phi-egress-lib.sh` beside the hook, and `test-plugin-hook-bash-wiring.sh` pins the two to the same `declare -f` output; a human clears a mark by deleting the file |
| embedding/rerank pilot client | the `alibaba` × `embedding`/`rerank`/`vision-embedding` cells — all now explicit `deny` (Alibaba de-listed; the pilot is not being pursued) |
| `scripts/eval/worker-digest/failure_router.py` | the `worker-failure-metadata` × `jira` × `ticketing` row (conditional): the router files and comments only a summary and body its own closed-alphabet check (`check-body`) passes, through the Jira CLI by absolute path, and logs one decision line per send. It does not read the matrix at runtime; `test-egress-matrix.mjs` 5d pins the conditional row |
| the peer bridge's egress gate | the `peer-desk` × `peer-telegram` × `peer-message` row (allow), evaluated in-process through the `evaluate` export of `egress-matrix-eval.mjs` (no spawn). The peer desk is a fresh session started for one peer under `~/.himmel/peer-bridge/desk/`; the taint gate lets it read nothing of ours, so the only text it holds, and the only text a reply to the peer can carry, is what the operator types into it. Every other corpus to `peer-telegram` stays default-deny, and `test-egress-matrix.mjs` pins the cell and the CLI's agreement with the import |
| the peer bridge's reply drafts (`checkOutbound` with `OutCtx.corpus = "operator-reply"`) | the `operator-reply` × `peer-telegram` × `peer-message` row (allow), evaluated in-process like the desk's. The corpus is text the operator typed into the Telegram operator bot as a reply to a peer escalation; it becomes a draft and leaves only after the operator approves the exact stored text with a counted tap, and the poller re-derives the corpus from the draft's `source` and re-checks lockdown and the content rules at approval. No other purpose is allowed for `operator-reply` to `peer-telegram`; `test-egress-matrix.mjs` pins the cell |
| the peer bridge's pairing card gate (`checkCardOutbound`) | the `peer-pairing` × `peer-telegram` × `peer-message` row (allow), evaluated in-process like the desk's. The corpus is our own two-line pairing card, which the poller builds from `self.stationName` and the current public station key. The gate rebuilds those exact bytes, checks the station name for a host and runs `redact_check` with no waiver, at queue time and again just before the send. No free text can pass it, the fingerprint is never in it, every other provider and purpose is denied for `peer-pairing` by its own row, and `test-egress-matrix.mjs` pins both rows |
| the peer bridge's envelope policy (`checkEnvelopeOutbound`, slice B) | the `peer-jobs` × `peer-telegram` × `peer-message` row (allow), evaluated in-process like the desk's. The corpus is the typed envelopes `jobs.ts`, the poller and `runner.ts` build from resolved values; every field is a closed enum, a bounded integer, a resolved SHA, a hex value the receiver compares or a suite path on a public repo, so no free text can leave through it. The policy re-validates the envelope with the receiver's schema and canonical encoder, runs the slice A content rules on line 3 alone, and passes line 4 only when it verifies as our own station key's signature over lines 2 and 3. No other corpus reaches `peer-telegram` through this row and no other purpose is allowed for `peer-jobs` to it; `test-egress-matrix.mjs` pins the cell |
| Atlassian MCP catalog capture (a one-off station script, not a shipped consumer) | the `mcp-tool-catalog` × `atlassian-mcp` × `catalog-fetch` row (allow, operator ruling 2026-10-08): an auth-only `initialize` + `tools/list` call to `https://mcp.atlassian.com/v1/mcp`, no ticket, vault or corpus content. Every `tools/call`, other purpose and other corpus stays default-deny; `test-egress-matrix.mjs` 6 pins the scope |

## Reviewed outside the matrix: the research path's Reddit lane

`scripts/web/research/research_path.py` fetches two hosts,
`www.reddit.com` (Scrapling, keyless) and `arctic-shift.photon-reddit.com`
(plain GET, keyless). They carry no row here: the matrix keys corpus content
leaving the machine, and this lane sends none. **Boundary:** the only text sent
is the research query the operator typed, URL-encoded into a search URL, plus
public thread ids and permalinks read back from Reddit's own results. Text taken
from a vault or corpus (luna, salus, handover state) is never sent. The code
enforces consistency, not provenance: `reddit_rung()` is built with one query
and raises on any other, the two fetchers refuse any URL outside their own
https host, and the browser may load Reddit-owned hosts only (a final URL off
`www.reddit.com` is refused). That the bound query is the operator's own is the
caller's contract: a caller that feeds the path from notes must still pass the
operator's typed query. Widening the lane to a third host or a derived query is a matrix
review, not a code edit.

## Invariants (enforced by the test)

- `default` is `deny`; `salus` × cloud is a **hard** deny via the `salus`
  wildcard, except the explicit `allow` inference rows for the six T3 harnesses
  (`salus × openai-codex × inference`, operator ruling 2026-10-08;
  `salus × google-antigravity × inference`, operator ruling 2026-11-23,
  Decisions 1246 & 1259; and, from decision 1375 R2 on 2026-11-26,
  `salus × anthropic|cursor|grok-harness|copilot-cli × inference`, where
  `grok-harness` is not `grok`, which hermes resolves to xai), the configurable
  non-hard `openrouter` row (default `deny`), `salus × ollama-cloud × extraction`
  (conditional on `graphify.salus_ollama_cloud_ok`), and the three decision 1866
  conditional rows (`salus × google-gemini-api|google-gemini-batch|google-colab × inference`,
  gated by `egress.google_private_corpora_ok` and denied by default).
  Since the operator ruling of 2026-11-28 the five non-Claude T3
  providers match `anthropic` on every other corpus and purpose except
  `adopter-repo × extraction` and Antigravity's three decision 1866 conditional
  cells (`gmail × inference`, `voice-audio × stt`, `voice-audio × inference`
  behind `egress.google_private_corpora_ok`, alongside `google-gemini-api`,
  `google-gemini-batch` and `google-colab`); `voice-audio` stays hard-denied for
  the other five T3 harnesses and every other non-local provider except
  `openrouter`, which keeps its own configurable non-hard `deny` row;
  API-key/hermes `google-gemini` stays hard-denied everywhere (keys stay
  unset); there are now **zero `pending-operator` cells** (the five
  Alibaba embedding/rerank cells were demoted to explicit `deny`); **DeepSeek +
  Alibaba are de-listed** for vault/handover egress (explicit `deny`), and stay
  `allow` on `himmel-code` only; no bulk pipelines over handover-state for any
  provider outside the six T3 harnesses above.
- `jina` (EU, Berlin; Elastic-owned) is allowed for `embedding` and `rerank`
  only, on `luna-personal`, `luna-clippings` and `himmel-code`, via explicit
  rows (operator ruling 2026-10-14; Jina legal 10.4: no training
  on customer request data), and, since the qmd per-collection egress enforcement, on every other qmd corpus
  except salus: `operator-repos` (ggs-local, ggs-bridge, agent-command-chain,
  station-ops, nvidia-steam-shader-cache), `jira-mirror`, `roadmap-plan` and
  `skill-index`. Every other purpose and corpus stays
  denied (default-deny, plus an explicit `himmel-code × jina × *` deny ahead
  of the himmel-code wildcard allow), and `salus × jina` is refused by the hard salus wildcard (the
  test pins that it resolves through that row). This only permits: the live qmd
  use stays off until the fork backend is installed. `jina` is distinct from
  `jina-reader` (US, keyless URL scrape).
- `openrouter` (US) is the remote qmd embedder and reranker (operator
  ruling 2026-10-15, blind A/B winner `qwen3-embedding-8b`
  plus `cohere/rerank-4-fast`): `embedding` and `rerank` only, via explicit
  rows, on every non-salus qmd corpus (`himmel-code`, `luna-personal`,
  `luna-clippings`, `operator-repos`, `jira-mirror`, `roadmap-plan`,
  `skill-index`). Every other purpose keeps its prior verdict.
  Query expansion (qmd's `generate` role, operator ruling
  2026-10-17) is its own purpose, `query-expansion`, so the `inference` cells
  (`himmel-code`, `handover-state`) are not widened: the same seven corpora get
  explicit allow rows and the raw query is the content sent.
  `salus × openrouter × embedding|rerank|query-expansion` are explicit HARD denies placed
  ahead of every openrouter allow and of the non-hard `salus × openrouter × *`
  cell; the test pins both the verdict and the row order. Salus stays on its
  own local-only qmd index and daemon. The qmd gate maps the host
  `openrouter.ai` (exact) to provider `openrouter`, accepts only the pinned
  models (`openai:qwen/qwen3-embedding-8b` embed, `openai:cohere/rerank-4-fast`
  rerank, `openai:google/gemini-2.5-flash-lite` generate; the matrix is per
  provider, so the consumer pins the model), refuses an unpinned model in any
  role, an unrecognised host and `models.openai_api_key` in the yaml; a missing or unparseable base URL is refused like an unrecognised one.
  The gate also refuses by path: a collection whose path overlaps a PHI root
  (graphify fence lists, a sibling salus config's paths, a `.salus` vault) is
  PHI whatever it is called. The gate also refuses a collection that exists
  only in the index database, a directory holding a `.salus` vault below it,
  an unreadable claude-glm config dir, a base URL carrying credentials, and a
  salus index without explicit local `embed` and `rerank` models; refusal text
  never echoes a URL's userinfo or an unparsed config line. The key lives only
  in the daemon environment (`QMD_OPENAI_API_KEY`); `QMD_GATE_REQUIRE_KEY=1`
  (set by the launcher) refuses a remote role with no key. `qmd_cmd`
  (`scripts/lib/qmd-bin.sh`) runs the gate before any himmel-launched qmd
  process when the config names a remote model. A hand-typed `qmd` on PATH
  bypasses it: salus is protected by living in its own local-only index.
  Windows launchers are out of scope (Windows is dropped).
- `openai-chatgpt` (Dots) and `xai-grokbot` (Grokbot), the operator's external
  personal assistants, may read through the audited qmd MCP read service for the
  purpose `luna-mcp-read`, and for nothing else. Each of the seven non-salus qmd
  corpora (`luna-clippings`, `luna-personal`, `himmel-code`, `operator-repos`,
  `jira-mirror`, `roadmap-plan`, `skill-index`) has its own literal `allow+log`
  row per provider, 14 in all (the `gmail` corpus below adds a fifteenth, for Grokbot
  only), so the service must append a ledger line per call.
  The purpose is read only: no write purpose is declared, and a write row waits
  for the stage that exercises it. `himmel-code × <provider> × *` is an explicit
  deny placed right after that provider's `luna-mcp-read` allow and ahead of the
  `himmel-code × * × *` wildcard allow, the same shape as the `jina` rows, so the
  wildcard cannot open `inference`, `extraction` or any other purpose for them.
  A later `himmel-code × <provider> × pa-*` allow row goes ahead of these two
  provider-wide denies or it is shadowed. Every other corpus stays default-deny
  for both providers, and `salus` and `voice-audio` resolve through their hard
  wildcards. `openai-chatgpt` is a different provider from `openai-codex`: no
  codex cell carries over, and the test pins that. Nested `handovers/`,
  `sessions/`, `chats/` and `repo: salus` notes inside the vault classify as
  `luna-personal`, so the matrix cannot tell them apart; they are governed by
  the consumer's per-key collection scope, `manager` role path and
  disk-frontmatter `salus` guards, not by this file.
  `scripts/qmd/qmd-collection-corpus.json` also maps the optional `luna-pa`
  clean-notes collection to `luna-personal` and `luna-clippings`, so it is mapped
  before it joins an index; the gate refuses an unmapped collection.
- **`gmail`** is the operator's Gmail archive as markdown (one file per email,
  `~/Mail/gmail-md`), indexed by its own local-only qmd index (`qmd --index gmail`,
  own daemon on loopback, own token), the same shape as salus. It is private mail,
  not PHI. One cell is unconditionally open (`gmail × xai-grokbot × luna-mcp-read`,
  `allow+log`, operator ruling 2026-11-27: Grokbot reads it through the audited
  read service, full result text leaves the machine, one ledger line per call),
  and four decision 1866 `inference` cells (`google-antigravity`,
  `google-gemini-api`, `google-gemini-batch`, `google-colab`) are `conditional`
  on the station switch `egress.google_private_corpora_ok` (shipped default
  denied). `gmail × * × *` is an explicit deny placed after those rows and the
  hard `* × google-gemini` deny and ahead of every other wildcard-corpus row, so
  `* × ollama-cloud × extraction` cannot open it. `anthropic`, `openai-api` and
  `openai-chatgpt` stay denied. The
  read service never includes `gmail` in a default search and refuses a search that
  mixes it with another collection; `scripts/qmd/qmd-collection-corpus.json` maps
  the collection `gmail` to the corpus `gmail`.
- **qmd enforcement.** qmd's model config is per index, not per
  collection, so salus lives in its own index (`qmd --index salus`, own
  `salus.yml`/db/daemon port, local models). `scripts/qmd/qmd-jina-gate.mjs`
  evaluates every remote model role (an `openai:` URI to a non-loopback
  endpoint) against every collection in an index through
  `egress-matrix-eval.mjs`, using `scripts/qmd/qmd-collection-corpus.json`
  (collection to corpora). A collection with no mapping is denied. The qmd
  plugin's `ensure-qmd-daemon.sh` runs the gate before it starts a daemon whose
  config names a remote model and refuses (exit 1) on a denial, a missing gate
  or a missing node. The gate also reads the index database (`sqlite3`
  read-only, active documents only): qmd embeds every active document whatever
  the config lists, so a collection dropped from `index.yml` but still active in
  the database counts, and an unreadable database fails closed. A role is
  remote when the config OR the environment names a remote model. The config
  writer (`scripts/luna/qmd-embed-model.sh`, before it writes or swaps) and the
  reindex runner (`scripts/luna/qmd-reindex.sh`, exit 10, before `qmd update`;
  the cadence runs it) call the same gate. Removing salus from a live index
  means `qmd collection remove salus` and a zero count from
  `SELECT count(*) FROM documents WHERE collection='salus' AND active=1` before
  any model change. A new qmd collection must be added to the map, and to the
  matrix if it needs a corpus, before it can join a Jina index.
- Run: `node scripts/guardrails/test-egress-matrix.mjs`.

## Changing the matrix

Every change is a PR through the normal CR flow — the matrix is
enforcement-path configuration. In particular the planned self-evolving
loop is structurally denied writes here: a widened cell
must always be a human-merged diff. Flipping a `pending-operator` cell:
change its `verdict` (typically to `allow+log`), delete `decision_needed`,
note the operator decision + date in `why`, update the test's expectations,
and cite the ratifying ticket in the commit.

## Open operator decisions carried in the matrix

- *(none)* — the former **Alibaba embedding/rerank** decision (five
  `pending-operator` cells) was **closed**: Alibaba de-listed for
  bad results, so those cells are now explicit `deny` and the pilot is not being
  pursued. Re-opening it would be a fresh operator ratification (a one-line PR
  flipping the relevant cells, per *Changing the matrix* above).
