---
description: Rebuild the luna or himmel graphify graph.
disable-model-invocation: true
argument-hint: "[luna|himmel|both] [--vault <path>] [--dry-run]"
---

Operator one-shot graphify refresh for the **luna** and/or **himmel** corpora.
Fires `refresh-graph-map.sh` per corpus **serially** (luna then
himmel), with the SAME per-corpus argument sets the daily cadence
(`graphmap-cadence.sh`) uses — the title/slug/tag literals, the
luna-vs-himmel corpus-root asymmetry (luna extracts the vault, himmel extracts
the repo, BOTH publish their curated MOC into the vault's `60-Maps/`), and the
fixed `claude-cli` backend.

This is the **full-corpus** path: it extracts every file of the corpus, capped per
run by its chunk and spend cap, so a large corpus can stop partway and a later run
continues. `semantic-update.sh` (the cadence's `--semantic` step) is the
**change-gated** path: it extracts only the files whose content hash changed since
the last stamp. Use `/graph-refresh` to rebuild from scratch, and let the cadence
keep a built graph current.

This is the on-demand path the cadence is the scheduled path for. It owns NO
safety itself — the runner (`refresh-graph-map.sh`) owns the fence (scratchpad
copy, never a live vault), the per-out-dir promote lock, the
freshness manifest, and the host-path guard. This
command just resolves the vault, builds the per-corpus argv, and fires.

Run:

```bash
bash scripts/graphify/graph-refresh.sh $ARGUMENTS
```

`$ARGUMENTS` stays UNQUOTED by design — this is the established repo convention: every `bash scripts/*.sh $ARGUMENTS` invocation in `.claude/commands/` is unquoted, and `handover-commit.md` records the identical rationale ("forwarded UNQUOTED so trailing flags are parsed as flags, not appended"). Claude Code's slash-command PREPROCESSOR substitutes `$ARGUMENTS` with the literal text the operator typed (it is a preprocessor placeholder, not a shell variable — per the `obsidian-triage:luna-upgrade` skill), so the operator's own quotes (`--vault "C:/my path"`) pass through verbatim and are honored by bash; the argument string therefore reaches graph-refresh.sh byte-intact, split into exactly the tokens the operator delimited. Quoting it (`"$ARGUMENTS"`) would instead collapse the whole list into ONE token and break flag parsing for the common `/graph-refresh both --dry-run` form (the wrapper would receive the single positional arg `both --dry-run` and reject it). Forward the operator arguments exactly as typed.

Common invocations:
- `/graph-refresh` — refresh BOTH graphs (luna then himmel).
- `/graph-refresh luna` — refresh only the luna graph.
- `/graph-refresh himmel` — refresh only the himmel graph.
- `/graph-refresh both --dry-run` — preview the exact `refresh-graph-map.sh` invocations without running them.
- `/graph-refresh --vault /path/to/vault` — override the vault root (default: `$LUNA_VAULT_PATH` if set, else `<user-profile>/Documents/luna`). On the luna run the override must resolve at/under the configured luna root; set `LUNA_VAULT_PATH` to ratify a different location.

The himmel run passes `--merge-into-live`: himmel's live graph is mostly AST nodes
from the hourly `ast-update.sh`, so the markdown extraction is merged INTO it
(`semantic-merge.py merge`, the step `semantic-update.sh` runs) rather than
promoted over it, and the promote shrink guard compares the merged graph with the
live one. A bare `graphify update .` refuses for the same shape;
`ast-update.sh` is the structural-refresh path. The luna vault graph is
markdown-only and keeps the plain promote. A failed run prints its reason and
log path.

After the refresh runs, the command prints `graphmap-cadence.sh status` so
cadence drift is visible alongside the ad-hoc refresh (advisory — a cadence
query failure never fails this command). On a successful **himmel** run it
prints a next-step hint to run `/graph-publish`, which publishes the live graph to
the graph-data branch (graph-cadence.sh does it on its own fires too, with no model
call, when the live graph is newer than the branch) — it does NOT auto-run it.

**Recovering an orphaned extraction.** When an extraction finished
but its promote never ran (the runner was killed mid-flight), re-promote it
without paying for a second extraction. `graph-refresh.sh` does not forward this
flag; call the runner directly, once per corpus, with the corpus's own argument
set:

```bash
bash scripts/graphify/refresh-graph-map.sh --name <name> --corpus-root <root> \
  --maps-dir <maps> --title <title> --slug <slug> \
  --promote-only /tmp/graphify-refresh-<name>-XXXXXX [--publish] [--force]
```

`--promote-only <dir>` runs only validate → extraction lock → promote lock →
harden → host-path leak scan → promote + manifest stamp; it does no corpus copy
and no extraction. `<dir>` must be a `graphify-refresh-<name>-*` scratch workdir
(holding `graphify-out/`) or its `*.quarantine` sibling (`graph.json` directly
inside). Each refusal exits `2` with nothing under the out dir touched: a bad
basename, an unparseable or empty `graph.json`, a `GRAPH_REPORT.md` without a
header, a `.graphify-corpus` / `.graphify-source-root` marker that disagrees
with `--corpus-class` / the canonical `--corpus-root` (a missing marker is
refused unless `--allow-unverified-corpus`), an out dir whose promoted manifest
is newer than the workdir's `graph.json` (unless `--force`), a live extraction
holding the lock, and `--no-update`. The MOC is published only with an explicit
`--publish`. The workdir is never deleted; on success the runner prints
`promoted; safe to remove <dir>`.

Timeout calibration lives in `refresh-graph-map.sh`; this command
forwards the caller's environment verbatim and does not set `GRAPHIFY_API_TIMEOUT`.

Environment:
- `LUNA_VAULT_PATH=<path>` — default vault root when `--vault` is not passed, and the configured root the luna run's `--vault` must sit at/under.
- `GRAPH_REFRESH_RUNNER=<path>` — override the `refresh-graph-map.sh` path (tests use a fake).
- `GRAPH_REFRESH_CADENCE_SCRIPT=<path>` — override the `graphmap-cadence.sh` path whose `status` is appended.

Exit codes:
- `0` all selected corpora refreshed successfully
- `1` usage error (unknown corpus / unknown flag)
- `2` environment error (`refresh-graph-map.sh` not found, the vault override is not a directory, or the vault preflight refused it -- PHI/denylisted/root/non-vault)
- `3` one or more corpus refresh runs FAILED (`refresh-graph-map.sh` exited non-zero, not a usage skip) -- investigate
- `4` no failures, but one or more runs were SKIPPED (usage at/over threshold, runner exited 3) and nothing else failed -- benign, retry later
