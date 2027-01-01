# qmd (himmel fork)

`[yotamleo fork]` of `qmd@qmd` (upstream [tobi/qmd](https://github.com/tobi/qmd),
plugin manifest v0.1.0).

## Why this fork

Claude Code eagerly spawns every enabled plugin's MCP server at session start
(no native lazy spawn). Upstream qmd declares a **stdio** server
(`{"command": "qmd", "args": ["mcp"]}`), so **every** session spawns its own
`qmd mcp` process and loads the same read-only search index into RAM again —
the largest per-session MCP footprint on this machine.

## The change

Two deltas vs upstream. The main one: the `qmd` MCP server is declared as a
shared **HTTP** endpoint instead of a per-session stdio process
(`marketplace/plugins/qmd/.mcp.json`):

```json
{ "mcpServers": { "qmd": { "type": "http", "url": "http://localhost:8181/mcp" } } }
```

All sessions now address ONE `qmd mcp --http --daemon` on `localhost:8181`.
The daemon requires `Authorization: Bearer <token>` (401 without
it, `/health` stays open). The token is a 0600 file the daemon generates on
first start (`$QMD_HTTP_TOKEN_FILE`, else `~/.config/qmd/http-token`; Claude Code strips `*TOKEN*` env vars from the headers helper, so a custom path also needs `QMD_HTTP_AUTH_FILE` set to the same file). The
plugin's `.mcp.json` sends it through `headersHelper`
(`scripts/qmd-auth-headers.sh`), and `ensure-qmd-daemon.sh` probes with it, so
the secret is never in the repo or on a command line. Restart the daemon once
after the fork pin moves (`qmd mcp stop`, then the next session start).
The daemon is brought up lazily by the plugin's own SessionStart hook
(`hooks/hooks.json` -> `${CLAUDE_PLUGIN_ROOT}/scripts/ensure-qmd-daemon.sh`),
so the startup path ships INSIDE the plugin and works from ANY session in ANY
repo where the plugin is enabled — not just himmel checkouts. The ensure
script is idempotent (alive-probe short-circuits), bounds the daemon start
with `timeout(1)` so a hung start cannot stall SessionStart, and fails loudly
on a foreign listener holding port 8181.

The plugin **name stays `qmd`** and the server **name stays `qmd`**, so the
skill reference (`qmd:qmd`) and the MCP tool prefix
(`mcp__plugin_qmd_qmd__*`) are identical to upstream in NAME — the
intentional content deltas below are the skill's other fork deltas;
everything else in the skill tree is verbatim upstream.

The `skills/qmd/` skill is copied from upstream (the upstream `release`
skill, which is qmd-repo maintenance tooling, is not vendored) with four
content deltas:

- **One line changed:** the skill's `allowed-tools` gains
  `mcp__plugin_qmd_qmd__*` — upstream allows only `mcp__qmd__*`, which does
  not match the plugin-scoped tool prefix the plugin itself produces
  (pre-existing upstream mismatch; harmless there, fixed here since we own the
  copy).
- **`allowed-tools` is space-separated and names no bare search call:** the
  agent-skills standard separates tools with spaces (upstream uses commas), and
  upstream's `Bash(qmd:*)` pre-approved the bare `qmd query` that the
  `block-bare-qmd-query` hook refuses. It is now `Bash(qmd get:*)`,
  `Bash(qmd multi-get:*)` and `Bash(qmd status:*)`; a search goes through
  `scripts/lib/qmd-bounded.sh`.
- **Install route:** the `compatibility`, Status and Setup lines point at the
  pinned fork (`docs/setup/new-machine.md` section 4e) instead of upstream's
  `npm install -g @tobilu/qmd`.
- **Collection scoping and measured query guidance:** `Collection Filtering`,
  the `Intent` and `HTTP API` examples, and the added
  `What works here (himmel fork, measured)` section require a non-empty
  `collections` list — query guidance measured on himmel's own collections with
  `scripts/eval/qmd-quality/qmd-quality.sh`; re-run that eval before changing
  it.

## Freshness & lifecycle

The index is sqlite+WAL, read per query, so a shared daemon serves docs added
by `qmd update` immediately — no restart or watch needed. Stop the daemon with
`qmd mcp stop`. Blast radius: a shared-daemon crash affects all sessions' qmd,
acceptable for a read-only index (a connect failure is loud in `/mcp`, not a
silent empty index).

A hung **vector** query is the one failure that is not loud: every
`vec` sub-query can time out while `lex` keeps working, so an agent's semantic
sweep silently degrades to keyword-only. The MCP client only sees
a timeout, so himmel detects it instead: `bash scripts/himmel-doctor.sh`
check `C40-qmd-vec` probes the server with one bounded `vec` query and names
the reason (timed out / tool error / no vector index / foreign listener on
8181 / empty or dropped reply). A refused connection is a WARN when qmd is set up
on the machine and an INFO skip when it is not, since qmd is optional. `HIMMEL_DOCTOR_QMD_VEC_TIMEOUT` (seconds) must be a positive integer; `0`
or a non-number falls back to 30 with an INFO, because curl treats `-m 0` as "no
timeout". If a `vec` call times out, run that check — do not retry-loop the query, and
treat a lex-only result as incomplete coverage, not a miss.

The daemon's native memory grows over hours and vec queries degrade as it does,
so the SessionStart hook also bounds it. On the
healthy path it reads the daemon's RSS with ONE `ps` call (no network) and, over
`QMD_RSS_CEILING_MB` (default `4096`; `0` disables), recycles it: a DETACHED
child SIGTERMs the daemon, waits up to 30 s for it to exit (then SIGKILL), and
starts a fresh one, so the session that noticed is never held for the unwind. A lock
(`~/.cache/qmd/recycle.lock`) lets exactly one of many concurrently starting
sessions recycle, and a stamp blocks another recycle for
`QMD_RECYCLE_COOLDOWN_MIN` minutes (default `30`). The recycler logs to
`~/.cache/qmd/recycle.log`. `himmel-doctor.sh` check `C45-qmd-daemon` reports the
daemon's RSS and uptime and WARNs over the same ceiling. There is no PowerShell twin
to carry it: Windows is not a supported platform.

## Remote embed models and the salus index

qmd's `models:` block is per index, so a collection the egress matrix denies for
a remote provider (salus first) must live in its own index on local models.
`ensure-qmd-daemon.sh` honours `QMD_INDEX_NAME` (reads
`~/.config/qmd/<name>.yml`, starts `qmd --index <name> --port <QMD_MCP_URL port>
mcp --http --daemon`). When the index config or `QMD_*_MODEL` names an
`openai:` model it first runs `scripts/qmd/qmd-jina-gate.mjs`, which checks each
collection against the matrix (`scripts/qmd/qmd-collection-corpus.json`; unmapped
means denied), plus every active collection in the index database, and refuses
to start on a denial, a missing gate or no `node`.
Local-only configs skip the gate. The shipped `.mcp.json` keeps its single
`qmd` entry; a second `qmd-salus` entry (port 8182) is added by the runbook, not
shipped always-on. Design: `docs/internals/egress-matrix.md`.

### OpenRouter for the non-salus index

The fork pin carries the `openai:` provider (yotamleo/qmd, added in cecc32a9; the pin is now 44fd0609). The gate
maps `https://openrouter.ai/...` to provider `openrouter` and accepts only the
pinned models, `openai:qwen/qwen3-embedding-8b` (embed) and
`openai:cohere/rerank-4-fast` (rerank) and `openai:google/gemini-2.5-flash-lite`
(generate); any other model, an unrecognised host, a missing or unparseable base URL, or a `models.openai_api_key`
line is refused (the refusal never prints the key). A collection is also refused
by its path, not only its name: a path equal to, inside or containing a PHI root
(`phi-roots` / `egress-denylist` under `~/.config/claude-glm`, the path of a salus
collection in a sibling index config, or a `.salus` vault) cannot go remote, and a
collection with no `path:` cannot be checked.

```yaml
models:
  embed: openai:qwen/qwen3-embedding-8b
  rerank: openai:cohere/rerank-4-fast
  openai_base_url: https://openrouter.ai/api/v1
```

The provider key goes ONLY in the daemon's environment
(`QMD_OPENAI_API_KEY`, set in the shell that launches the daemon), never in
`index.yml`, a committed file or a worker's environment. The SessionStart hook
never forwards a session's `QMD_OPENAI_API_KEY`: for a remote config it reads
the key from `~/.himmel/state/qmd-daemon.env` (override: `QMD_DAEMON_ENV_FILE`;
a `QMD_OPENAI_API_KEY=...` line, mode 0600 or 0400, else the file is refused),
and it will not start a remote daemon without it. Salus keeps its own
local-only index (`QMD_INDEX_NAME=salus`, `salus.yml`, port 8182).

### Starting the salus daemon and proving it stays local

Start it with its own index name and port (no provider key, local models only); its
state files carry the name too (`mcp-salus.pid`, `recycle-salus.*`, `starting-salus`):

```bash
env QMD_INDEX_NAME=salus QMD_MCP_URL=http://localhost:8182/mcp bash marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh
```

Prove the salus index and its local models answer a query with no network by
running the CLI in a network-less namespace; any remote call would fail there.
This exercises the query path in a separate CLI process, not the running
daemon, which uses the same `salus.yml` models (`ss -tnp` on the daemon pid
shows its open connections):

```bash
env QMD_TIMEOUT_SECS=240 unshare -rn bash scripts/lib/qmd-bounded.sh --index salus vsearch "egress matrix denied hosts" -n 3
```

Measured 2026-10-16: the salus daemon listened on 8182 next to the shared one
on 8181, and the namespaced CLI query returned salus documents. The daemon requires
the fork's HTTP auth token like the shared one.

Keep generated and boilerplate paths out of a code collection with an
`ignore:` list in its `index.yml` entry (for example `graphify-out/**`,
`**/fixtures/**`, `marketplace/plugins/*/README*.md` on the `himmel`
collection); the next `qmd update` drops the matching documents. Measured on
12 fixed queries, this removed noise but did not change any top-5 hit.

Switching an existing index is copy-and-swap, never in place: the index must
never mix local and remote vectors (qmd checks no vector's model at query time).
`scripts/luna/qmd-embed-model.sh reembed|swap` builds the copy, holds the swap
lock across the rename and flips the config, for the `gemma` and `qwen` local
aliases and the `remote` route; no swap to a remote model has been proven on a
test VM yet.

### The gmail index

The operator's mail archive (`~/Mail/gmail-md`, collection `gmail`) is its own local-only index
(`QMD_INDEX_NAME=gmail`, `~/.config/qmd/gmail.yml`, local models) with its own daemon on port 8183
and its own bearer token, so it never shares a process, a port or a token with the shared index
on 8181. Point both token variables at the gmail token file; the daemon and the probe then use the
same one:

```bash
env QMD_INDEX_NAME=gmail QMD_MCP_URL=http://localhost:8183/mcp QMD_WAIT_TRIES=40 \
  QMD_HTTP_TOKEN_FILE="$HOME/.config/qmd/http-token-gmail" QMD_HTTP_AUTH_FILE="$HOME/.config/qmd/http-token-gmail" \
  bash marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh
```

A big index takes about 20 s to answer its first initialize, so raise `QMD_WAIT_TRIES` (one-second
probes after the start; default 5). Every named index keeps its own state under `~/.cache/qmd`:
`mcp-<name>.pid`, `mcp-<name>.log`, `recycle-<name>.lock|stamp|log` and `starting-<name>`. A pid is
recycled only when its argv names that index (`--index <name>`; the default index has none), so a
recycle of gmail can never stop the shared daemon, nor the other way round. A named index also
counts as running only when `mcp-<name>.pid` names a live `--index <name> --port <N>` process
whose port is the one in `QMD_MCP_URL`, so a URL that reaches another index's server is refused
(exit 1), never reported healthy. A named index may not use port 8181, whatever the URL spelling.

To start it at login, run the same line with `--install-boot-unit` added after the script path. It
writes `qmd-daemon-gmail.service` (the shared index keeps `qmd-daemon.service`) and bakes in
`QMD_INDEX_NAME`, `QMD_MCP_URL`, `QMD_HTTP_TOKEN_FILE`, `QMD_HTTP_AUTH_FILE` and `QMD_WAIT_TRIES`
from the environment you ran it in. Token paths must be absolute there.

systemd owns the server while that unit is installed: a session that finds it down runs
`systemctl --user start` on the unit instead of starting its own copy, so closing the session does
not stop search. After a crash systemd starts the server again in about 5 seconds. A deliberate stop (`qmd mcp stop`,
SIGTERM) stays stopped until the next session start. The install moves a server that already runs
into the unit, which interrupts search for a moment.

An older unit (`Type=oneshot`) keeps its old behaviour, closing a session can still stop search,
until you run this once; the doctor names such units:

```bash
bash marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh --upgrade-boot-units
```

It rewrites the units of all indexes with their settings kept, moves each running server into its
unit, and leaves a stopped server stopped. Each older file is kept next to its unit as
`<unit>.older.<random>`. A unit with edits of your own is left alone and reported. When a server could
not be moved, the command says so and fails; run it again.

`luna-mcp` reaches this index through `LUNA_MCP_INDEXES` (see its README), with the url
`http://localhost:8183`, the token file and `gmail.yml`; it searches `gmail` alone and never as part
of a default search. Prove the daemon stays local: list its open connections with `ss -tnp` on the
pid in `~/.cache/qmd/mcp-gmail.pid`; only loopback peers and its own listener should appear.

## Turning the daemon off on purpose

The SessionStart hook relaunches the daemon in every new session, so killing it
by hand does not stick. To keep it off (for example while gaming, since its
embed/expand/rerank models contend for the GPU):

```bash
bash marketplace/plugins/qmd/scripts/qmd-daemon-switch.sh off   # create the flag, stop the daemon
bash marketplace/plugins/qmd/scripts/qmd-daemon-switch.sh on    # remove the flag, run ensure-qmd-daemon.sh
```

While the flag file `~/.himmel/state/qmd-daemon.off` exists (override the path
with `QMD_DAEMON_OFF_FLAG`), or `QMD_DAEMON_DISABLED=1` is set in one shell,
`ensure-qmd-daemon.sh` prints one INFO line and exits 0 without probing or
launching. The flag file, not the variable, also stops `qmd-bounded.sh` and
`qmd-reindex.sh`, so no paid embedding is sent. `himmel-doctor.sh` check `C40-qmd-vec` reads INFO "qmd off by
operator" in that state.

Keep it off for less than ten minutes while agents work. An open Claude session
stops asking after about 13 to 18 minutes, a session that starts meanwhile after
about 7 seconds, and neither asks again: restart those sessions (T3: command
palette, "Restart agent session"). So do long work on the index, such as a
clean-up, on a copy (`VACUUM INTO`) while the daemon runs, and turn it off only to
swap the files. `off` returns before the daemon has ended: wait until its process
is gone, then move the old index away together with its `-wal` and `-shm` files.
Nothing may update the index between the copy and the swap; the copy would lose it.

## Upstream watch

The standalone `qmd` CLI installs from a local clone of the carried fork
`yotamleo/qmd` until tobi/qmd#1029 is fixed upstream (pinned to an immutable commit SHA rather than a mutable branch
— cloned + built with bun, then junctioned/symlinked onto the bun-global
`@tobilu/qmd` path — `scripts/lib/qmd-bin.sh`), not
`bun add -g @tobilu/qmd` (that command EPERM-wedges on this project's
machines and bun blocks its postinstall script). The fork carries two
commits on top of `tobi/qmd` main that make the `bin/qmd` launcher forward
SIGINT/SIGTERM/SIGHUP to its bun child (upstream PR
tobi/qmd#1030), so an interrupted query never leaves an orphaned process. When
that merges, the install pins back to `tobi/qmd` and `qmd_install` re-points an
existing clone's origin in place (an earlier fork was dropped the same way). This
plugin's **manifest + skill** stay pinned separately and are low-churn.
Re-sync `skills/qmd/` from `tobi/qmd` if the upstream search skill changes
materially, keeping both skill deltas above; re-sync the CLI clone per
`docs/setup/new-machine.md`.
