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
