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
- `restates` names no data source, or a data source path is not a file. So an
edit to an anchored line fails CI until its row is checked and updated.

## Edges

- 16 site lines are also kept, word for word, in the `ALLOW` list of
  `scripts/docs/test-docs-dropped-terms.sh`, which the stale-model scan owns. They are
  in `afk-mode.md`, `running-a-chief.md`, `operator-conventions.md`,
  `retask-channel.md` and `lane-calibration.md`. A change to one of those
  lines must update both lists.
- The ALLOW list is never edited from here.
- The drift tracking of the guide pages (`scripts/upstreams.json`), the
  registry-change drift rule and the lint for unregistered claims come in
  later slices. They wait on the stale-model scan's current-models helper.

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
5. the alias table has no id for a row's Claude family or an id older than its `tuned_for`, or a copy's
   `model:` line is not a family of its row;
6. a `sent_by` script is gone or does not name `prompt-target.sh`.

It also fails when a script other than the reader and the suites names the record.

**When a guide changes**, the PR that adds or edits sites with the new `guide` also
updates the record. Rule 3 fails until every row of that family has been read against
the new guide and says so in `checked`. Rule 4 fails until a file whose sentence now
rests on the new guide says so in `tuned_for`. A prompt the new guide leaves
unchanged keeps its `tuned_for` and goes on running on the older model.
