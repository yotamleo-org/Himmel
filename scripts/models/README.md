# Model wording inventory

`wording-sites.json` lists each place in the repo that states how a model
behaves. Examples are an effort equivalence, a padding or early-stop
tendency, a context-window family rule, and a benchmark verdict. When a model
or a prompting guide changes, re-check every site of the affected families
against the new guide.

The file holds claims, not model ids. Stale model ids are the job of the
stale-model scan. A ruling or a routing policy is not a claim either. "Haiku is a
leaf" is a ruling. "Haiku 5.5 is Anthropic's subagent tier" is a claim.

## Schema

`data_sources[]` lists the files that already hold a model fact as data. The
inventory points at them and does not copy their values. These files are the
routing table, the lane list, the price tables and the plugin profiles.

| Field | Meaning |
|---|---|
| `id` | unique, shared with the site ids |
| `path` | repo-relative file |
| `key` | the key or field that holds the fact |
| `families` | model families the fact covers |
| `holds` | what the data says, in a few words |
| `owner` | the ticket whose design owns that data |

`sites[]` lists only the sentences that no data file holds.

| Field | Meaning |
|---|---|
| `id` | unique, stable name for the site |
| `file` | repo-relative file |
| `anchor` | a verbatim, single-line substring of the claim at the base commit |
| `families` | `haiku`, `sonnet`, `opus`, `fable`, `gpt`, `gemini` |
| `claim` | the behaviour claimed, in plain words |
| `source` | the guide URL, decision or measurement it rests on |
| `guide` | the prompting guide version the claim rests on, `"<family> <major>[.<minor>]"` (`"fable 5.2"`), else `null`. Non-null only when the source is a prompting guide that names a version or sits at a versioned address; a model page, an eval or a measurement is `null` |
| `kind` | `prose`, `code-comment`, or `code` (logic or a printed message that encodes the claim) |
| `restates` | optional. Set when the line repeats a data source's fact and adds a claim of its own. The row lists only that added claim |

A line that only repeats a data source's fact gets no row. Examples are a
per-family compaction ceiling, a price, or a tier-to-model map.

## Check

`bash scripts/models/test-wording-sites.sh` fails in these cases:

- a site's file is gone, or its anchor is no longer in that file;
- an anchor spans more than one line;
- `id`, `file`, `anchor`, `claim` or `source` is missing;
- `kind` is not `prose`, `code-comment` or `code`;
- a family is not one of the six listed above;
- a row has no `guide` key, the value is malformed, its family is not one of the
  row's `families`, or a non-null `guide` has a source that does not mention prompting
  (whether a source is a prompting guide is for the reviewer to judge);
- `restates` names no data source, or a data source path is not a file;
- a data source's `key` is not in its JSON file, or its table holds no row.

So an edit that changes the anchored words fails CI until the row is updated. Check
the row yourself when you edit another part of the line.

## Edges

- Many site lines are also kept, word for word, in the `ALLOW` list of
  `scripts/docs/test-docs-dropped-terms.sh`, which the stale-model scan owns. Before
  you change a site line, search that list for it and update both.
- The ALLOW list is never edited from here.

## Unlisted sentences

`bash scripts/models/check-wording-sites.sh` fails on a sentence that names a
model version, states a behaviour and has no row. Add a `sites[]` row. When the
sentence states no behaviour, add a `not_claims[]` row instead, with `file`,
`anchor`, `why` and `line_sha256`. Hash the full UTF-8 line without its closing
newline. Any edit to that line requires a fresh review, even if the anchor
still matches. If it now makes a claim, move it to `sites[]`.

The check reads Markdown in `docs/`, `scripts/`, `.claude/agents/` and
`.claude/commands/`. Under `marketplace/plugins/<plugin>/` it reads
`skills/`, `agents/` and `commands/`. It also reads each `CLAUDE.md`.
It skips directories named `test`, `tests`, `fixture` or `fixtures` and the
generated `docs/tooling-catalog.md`. Add a row by hand for a claim in code, in the root
README or on the site. It reads one line at a time and looks for set phrases. It does not see a
claim that names no version, or one that wraps over two lines. It reads tracked
files only, so `git add` a new page before a local run.

## Drift

`bash scripts/check-plugin-drift.sh --model-wording` reads the `model_wording` block
of `scripts/upstreams.json`; it needs no GitHub login and files nothing. The full run
includes it, but checks nothing at all when `gh` is not signed in. It prints one finding, with every site of the family,
for each of these:

- a model id in `lanes.json`, `critics.json`, `supported-models.json` or
  `model-prices.tsv` that `known_ids` does not hold;
- a tracked guide or model-list page whose sha256 changed, or that is gone or moved.

Use letters, numbers, dots, underscores or hyphens in a guide name so the issue
can track it across runs. A page that did not answer reads `UNCHECKED`.
Re-check the listed sites, then add the
id to `known_ids` or set the new sha256.

A PR that adds a model id to one of these lists adds it to `known_ids` too, after a
re-check of the listed sites: `test-check-wording-sites.sh` fails until then. Only
Claude (haiku, sonnet, opus, fable), `gpt-<number>` and `gemini-` ids are recognised; a
new model line needs a change to the pattern in the script.

## Prompt targets

`prompt-targets.json` records, for each prompt written for a model guide, the
model version its text is for. `scripts/lib/prompt-target.sh` is its one reader; the
launchers that use it and the off switch `PROMPT_TARGET_OK=1` are in
[docs/launchers.md](../../docs/launchers.md#prompt-targets).

| Field | Meaning |
|---|---|
| `surfaces[].file` | repo-relative prompt file |
| `surfaces[].copies` | optional. Other files that carry its tuned paragraphs and share its record |
| `surfaces[].targets.<family>.tuned_for` | the version the text was written for. An older launch is refused |
| `surfaces[].targets.<family>.checked` | the newest guide of that family the text was read against. A newer launch gets a note |
| `surfaces[].sent_by` | the scripts that launch a model with the file, or `agent-tool` for text that agent files carry |
| `scan` | globs whose every file must be classified |
| `untuned` | files under those globs that quote no guide |

A version is `<major>` or `<major>.<minor>`. A family with no entry makes no claim.

`bash scripts/models/test-prompt-targets.sh` fails in these cases:

1. a row has no `file`, the file or a copy is gone, `sent_by` is empty, a version
   or family is malformed, or `checked` is below `tuned_for`;
2. a file a `scan` glob matches is in no row, `copies` or `untuned` list, or in two;
3. a row's `checked` is not the newest guide `wording-sites.json` cites for that
   family, or it cites none;
4. a row's `tuned_for` is not the newest guide the sites in that file and its copies
   cite for the family, a row's family has no such site, or a guide-cited site is in a scanned
   file that has no row for its family;
5. the model list has no default for a row's Claude family or an id older than its `tuned_for`, or a copy's
   `model:` line is not a family of its row;
6. a `sent_by` script is gone or does not name `prompt-target.sh`.

It also fails when a script other than the reader and the suites names the record.

**When a guide changes**, the PR that adds or edits sites with the new `guide` also
updates the record. Rule 3 fails until every row of that family has been read against
the new guide and says so in `checked`. Rule 4 fails until a file whose sentence now
rests on the new guide says so in `tuned_for`. A prompt the new guide leaves
unchanged keeps its `tuned_for` and goes on running on the older model.

## Model ladder

`supported-models.json` (version 1) also holds the tier ladder. `scripts/lib/supported-models.cjs`
checks its shape, `model-data.mjs` loads it, and `node scripts/lanes/route.mjs ladder show|same|resolve`
answers from it. `route.mjs` derives its `classes` and `ladder` from the bands.

| Key | Meaning |
|---|---|
| `bands[]` | `{name, from, efforts}`, lowest first. A line's band is the last one whose `from` is at or below its rank. `efforts` are the band's rungs |
| `lines{}` | `<prefix>:<name>` to `{rank}`: 0 to 100, or `null` for unranked, with an optional `provisional` or `why` |
| `family_patterns[]` | `{re, family}`: the family of an id the list does not hold |
| `models[].rank` | optional override of the line's rank for one model |

An unknown id takes a line's rank only when the rest of the id, without the family prefix and version,
is exactly that line's name. It is never refused.

`HIMMEL_MODELS_OVERLAY` names a JSON file that adds or overrides `bands`, `lines` and `models` by
name or id. An invalid overlay is ignored as a whole, with one warning.
