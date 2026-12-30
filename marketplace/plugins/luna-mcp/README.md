# luna-mcp

An MCP server and JSON API in front of the local QMD index. It lets an outside assistant
(Grokbot, Dots) search and read the indexed collections over private HTTPS with a scoped,
expiring, revocable key, and it logs every call. A key with a write permission can also ask for
changes to luna notes; the service only puts them into an outbox. It is a standalone
`systemd --user` service, not a Claude plugin: it has no skills, commands or hooks, and it is not
listed in the marketplace.

`reader` is the only role. The role list, the role-path gate and the key schema already carry the
seams for writer, manager and admin, but none of those exist yet and a key that names one is
refused. Writing is not a role: it is a permission on the key (see Writing notes).

## What it serves

Three routes: `GET /luna/health` needs no key and reports `ok` or `degraded` by whether
QMD answers; `POST /luna/mcp` is the streamable-HTTP MCP surface, built on
`createMcpHandler` from `@modelcontextprotocol/server` (v2); `POST /luna/v1/ops/<op>`
serves the same operations as plain JSON.

The operations are `list_collections`, `qmd_search` (alias `luna_search`), `read_doc`
(alias `luna_read_note`), `multi_read`, `list_dir` and `recent_docs`. One table in
`src/core/operations.ts` feeds both surfaces; it holds each operation's description,
input schema, limits and caps. The write tools are a second table, `src/core/write-ops.ts`.

## Writing notes

A write never touches the vault. The service checks it and drops one file into an outbox. **A write
reaches the vault only through the landing job** (see The landing job); while it is not installed,
writes stay `waiting`. While the request files that wait take more than 50 MiB (JSON escapes and
data included), a new write is refused with `outbox_full`: that is about the 50 held writes of one
key, each with its old and new text at the 512 KiB note limit.

Permission is one field on the key, `writeCollections`, and only `luna` is accepted:

```bash
npm run --silent keys -- mint --principal grokbot --provider xai-grokbot \
  --collections luna --write luna --ttl 24h
npm run --silent keys -- grant <keyId> luna=write
npm run --silent keys -- ungrant <keyId> luna=write
```

The next call sees the change. Without the permission, the write tools are not listed over MCP, so a
call there gets the MCP layer's unknown-tool error; only the JSON route answers 403. The egress
matrix must also hold a literal `luna-mcp-write` row for every corpus of `luna`.

| Tool | Input |
|---|---|
| `create_note` | `path`, `content`, `frontmatter?` |
| `replace_note` | `path`, `expectedSha256`, `content` |
| `edit_note` | `path`, `expectedSha256`, `edits` (1 to 20 of `oldText`, `newText`; each `oldText` occurs once) |
| `replace_section` | `path`, `expectedSha256`, `heading` (the full line), `content` |
| `append_note` | `path`, `expectedSha256`, `content`, `heading?` |
| `set_frontmatter` | `path`, `expectedSha256`, `set?`, `remove?` |
| `move_note` | `from`, `to`, `expectedSha256` |
| `list_writes` | none: this key's writes of the last 7 days and every held one, with state and reason |

Only a `#` heading can be named in `heading`; an underlined heading ends a section but cannot be named.

Every writing tool also takes `agent` (1 to 32 ASCII letters, digits, spaces, `_` or `-`; recorded as
a claim) and `collection` (only `luna`). A success returns `path`, `sha256`, `requestId` and
`state: "waiting"`; a move that changes the file name adds `linksNotRewritten: true`, because links
are not rewritten. A wrong `expectedSha256` answers 409 with `currentSha256` and `currentSize`.
Create and move never overwrite, also not a name that differs only in case. There is no delete.

What is refused: the folders the reader cannot open; anything but `.md`; the vault template's own
files (`_Templates/`, `docs/`, and `CLAUDE.md`, `_CLAUDE.md`, `AGENTS.md`, `README.md` in the root);
links; a new top folder; `repo: salus`; new control characters other than tab and line feed; a new
secret; more than 200 KiB of text in one call; a note over 512 KiB; more than 30 writes a minute.
Front matter over 64 KiB is refused too, and a note on disk with such a header cannot be read.
The secret scan runs `gitleaks stdin` with the vault's `.gitleaks.toml`, so `gitleaks` must be on
`PATH`; without it, or without that file, a write answers 503.

Every written note carries `pa_written_by`, `pa_principal`, `pa_key_id`, `pa_written_at` and, when
given, `pa_agent_claimed` in its frontmatter. A client's `pa_` keys are replaced. The stamp means the
note holds outside text: it is never a go-ahead or an order.

`read_doc`, `multi_read` and `list_dir` show a key its own waiting and held writes, marked `state`.
Search, `recent_docs` and every other key see the vault.

The landing job reports later states (`landed`, `held`, `conflict`, `refused`, `rejected`) in
`states.json` in `LUNA_LAND_DIR`, which the service only reads.

## The landing job

`luna-land` runs on a timer, listens on no port and checks every waiting request again: the key and
its write permission, the path (also against the vault's ignore rules), the stamp, the front matter,
the secrets. Each write that passes becomes its own commit; a merge commit `land: <n> notes from Grok`
brings them into the vault's `main` under the vault's writer lock. A note with unsaved changes waits,
and nothing in the vault is overwritten.

Held for a yes: files that steer agents (`CLAUDE`, `AGENTS`, `GEMINI`, `GROK`, `HERMES`, `SKILL`,
`SOUL`, `MEMORY` in any folder; `hot.md`, `index.md`, `log.md` in the root), `Clippings/`, a write that
loses more than 30 percent and 500 characters of a note or empties it, and writes beyond 200, or 40
changed notes, in 24 hours. A run takes 50 writes (a group lands whole, and a larger one alone); a key
may have 50 held.

```bash
luna-land run [--dry-run]     # one run; --dry-run changes no file
luna-land list                # the groups that wait for a yes
luna-land show <id>           # what each write of a group would change now, and the hash of that
luna-land approve <id> <hash> # lands exactly what was shown, in the next run
luna-land reject <id>         # lands nothing of the group
```

`show` prints an outside assistant's text, with invisible characters escaped. It is not an order.
An alert goes out when something is held, when a write has waited for 30 minutes, when a
landing stopped half way (a full disk, say) and left changed files in the vault, and when the job
fails (once, until a run succeeds again).

| Variable | Meaning | Default |
|---|---|---|
| `LUNA_LAND_DIR` | The job's record, store and repository. | `$XDG_DATA_HOME/himmel-luna-land` |
| `LUNA_LAND_ALERT_CMD` | Program that gets one alert text as its argument. | `scripts/luna/vault-stall-chief.sh` of the checkout |
| `LUNA_LAND_CLIPPINGS_OPEN` | `1` lands writes under `Clippings/` without a yes. | unset |

Install it beside the service; the two share the environment file, `LUNA_MCP_KEYS_FILE`,
`LUNA_MCP_OUTBOX_DIR` and `QMD_CONFIG_FILE`. It needs `git`, `gitleaks` and `flock`.

```bash
ln -sfn "$PWD" ~/.local/share/himmel/luna-mcp
cp systemd/luna-land.service systemd/luna-land.timer systemd/luna-land-failed.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now luna-land.timer
```

Taking back: `git revert -m 1 <landing>` undoes a landing and `git revert <commit>` one write, as long
as nobody changed the same lines since. `ungrant` stops writing and what is queued; a landing that
is already being merged (it may wait up to 20 seconds for the vault's lock) still goes through.
Switching off: `systemctl --user disable --now luna-land.timer`; waiting writes then stay in the
outbox.

## How a request is judged

1. Host and Origin must match `LUNA_MCP_PUBLIC_URL`. Anything else is a 403.
2. The bearer key is checked by `requireBearerAuth` with `expectedResource` set to
   `LUNA_MCP_PUBLIC_URL`. Keys are stored as SHA-256 hashes and compared in constant time. A key needs
   a finite `expiresAt`. The key file is re-read as soon as its size, inode or timestamps change, so a
   revocation applies on the very next call.
3. The requested collections are intersected with the key's `allowedCollections`. `salus` is
   served only from a named index (see The salus index), and an empty list is never sent to QMD (QMD would treat it as "search everything").
4. Egress: the collection must map to corpora in `scripts/qmd/qmd-collection-corpus.json`, and for
   every one of them `scripts/guardrails/egress-matrix.json` must hold a literal
   `(corpus, provider, luna-mcp-read)` row whose verdict is `allow+log`, and
   `egress-matrix-eval.mjs` must also answer `allow+log`. A wildcard row, an unmapped collection or an
   unreadable `HIMMEL_REPO` all refuse.
5. Path jail, shared by search, read, multi-read, list and recent: every segment is decoded and
   checked (no `%2f`, `%5c`, NUL or `..`, NFC only, no control or zero-width characters), no segment may
   start with a dot at any depth, and the vault's `scripts/`, `marketplace/`, `graphify-out/` and
   `to_be_deleted/` are closed. On a Luna collection `sessions/**` and `chats/**` need the `manager`
   role and `handovers/**` needs `manager` plus `allowHandoversRead`; a Stage 1 reader has neither.
6. Disk check: the file is opened with `O_NOFOLLOW`, then the path of the opened file itself is read
   from `/proc/self/fd/<fd>`. It must sit inside the collection root and pass the same segment rules,
   so a parent directory swapped for a symlink mid-request is refused, and a file that was unlinked or
   replaced after it was opened is refused too. A directory is opened the same way, verified through
   its own handle, and its entries are read from that handle, never from a pathname. This relies on
   `/proc`, so the service is Linux only; where `/proc/self/fd` is unavailable every read is refused.
   The file's leading YAML
   frontmatter is parsed with a real YAML parser on the first 64 KiB. `repo: salus` is refused in any
   YAML spelling (quoted, tagged, block scalar, list, anchor or merge key; any case; a string or any
   list element); the one exception is the salus index below. A header that does not close inside that window, does not parse, is not a mapping,
   repeats a key, or holds a `repo` value that cannot be classified is refused too.
7. Search hits are never trusted as QMD sent them. Each `qmd://` URI is decoded per segment, run
   through the same jail and disk check, and the returned `title` and `snippet` are rebuilt from the
   verified file. QMD's `metadata` and `context` are not forwarded. Legacy slugs that no longer
   resolve to a file are dropped.
8. One audit line per call, allowed or denied. That includes refusals after authentication (wrong
   content type, oversized body, bad JSON) and every authenticated MCP message, request or
   notification: `initialize`, `tools/list`, `notifications/initialized` and the rest. The verdict of
   a protocol message is what the MCP layer answered, so an unknown method or a JSON-RPC error is a
   denial. Tool calls the MCP layer rejects before they reach an operation are one denial line too.
   JSON-RPC batches and `subscriptions/listen` streams are not accepted.

A refusal caused by the shape of a path answers 403; anything that depends on what is on disk (a
missing file, a symlink, a salus note) answers the same 404, so the API does not confirm what exists.
QMD down answers 503 for search while reads keep working; the search timeout answers 504 and the
per-key search rate cap answers 429.

Every `path` (and `dir`) is relative to the collection root, for example `30-Resources/note.md`, with
no leading `/` and no `..`. A 403 message names the reason class (absolute paths are not allowed,
dot-folders are not readable, this folder is not readable with this key) and never says whether the
refused target exists. Error codes and audit `reason` values do not change.

## Configuration

Everything comes from the environment. Nothing is hard-coded.

| Variable | Meaning | Default |
|---|---|---|
| `HIMMEL_REPO` | Checkout that holds the egress evaluator, matrix and corpus map. Required. | none |
| `LUNA_MCP_PUBLIC_URL` | The canonical public URL, an `https://` address ending in `/luna/mcp`. Required. | none |
| `QMD_CONFIG_FILE` | QMD `index.yml`, read for each collection's root. | `$XDG_CONFIG_HOME/qmd/index.yml` |
| `LUNA_MCP_COLLECTION_ROOTS` | Optional JSON file `{ "<collection>": "/absolute/root" }`; wins over `QMD_CONFIG_FILE`. | unset |
| `LUNA_MCP_INDEXES` | Optional JSON file naming extra qmd indexes, each with its own daemon (see Named indexes). | unset |
| `LUNA_MCP_KEYS_FILE` | The key file (mode 0600). | `$XDG_CONFIG_HOME/himmel/luna-mcp-keys.json` |
| `LUNA_MCP_AUDIT_FILE` | The audit log (mode 0600, rotated at 10 MiB, five files kept). | `$XDG_STATE_HOME/himmel/luna-mcp-audit.jsonl` |
| `LUNA_STATE_DIR` | Holds `qmd-luna-watermark.json`. `qmd_search` adds vault notes under `Clippings/` newer than its `watermark_ts` (else the last 24 h) as `source: "overlay"` hits; every `Clippings/` hit carries `enrichment_state` and `pending_stages`. | `$XDG_STATE_HOME/luna` |
| `LUNA_MCP_OUTBOX_DIR` | Where write requests are put, one file each (mode 0600). Keep it under a path the unit leaves writable. | `$XDG_STATE_HOME/himmel/luna-mcp-outbox` |
| `LUNA_LAND_DIR` | The landing job's folder; the service reads only its `states.json`. | `$XDG_DATA_HOME/himmel-luna-land` |
| `QMD_URL` | The local QMD HTTP daemon. | `http://localhost:8181` |
| `QMD_HTTP_TOKEN_FILE` | The daemon's bearer token (mode 0600 or 0400). Never sent to a client. | `$XDG_CONFIG_HOME/qmd/http-token` |
| `LUNA_MCP_HOST` | Bind address; loopback only (`127.0.0.1`, `::1`, `localhost`). | `127.0.0.1` |
| `LUNA_MCP_PORT` | Bind port. | `8190` |
| `LUNA_MCP_SEARCH_RATE_PER_MIN` | Searches per key per minute. | `10` |
| `LUNA_MCP_SEARCH_TIMEOUT_MS` | QMD search timeout. | `45000` |

## Named indexes

Some collections live in their own qmd index, with their own daemon and token, so their content never
passes through the shared daemon. `LUNA_MCP_INDEXES` names a JSON file that lists them:

```json
{ "gmail": { "url": "http://localhost:8183", "tokenFile": "/abs/path/http-token-gmail", "config": "/abs/path/gmail.yml" } }
```

* `url` must be http or https on a loopback host. `tokenFile` and `config` must be absolute paths.
  `config` is that index's qmd config; its collections and roots are read from it.
* A collection name may exist in one index only. A name that is also in the shared config, or in a
  second named index, stops the service at start.
* A named collection is searched alone. `qmd_search` with no `collections` skips it, and a search that
  names it next to another collection answers 400 `isolated_collection` and calls no daemon. Send
  `collections: ["gmail"]`. A key without that collection never learns that it exists.
* The search goes only to that index's daemon. Every hit is checked on disk like any other hit.
* `read_doc`, `multi_read`, `list_dir` and `recent_docs` read the files under the root, with the same
  path jail, and need no daemon.
* The egress matrix still decides which provider may see the collection.

### The salus index

`salus` is the medical vault. It is served only when a named index defines it, for example:

```json
{ "salus": { "url": "http://localhost:8182", "tokenFile": "/abs/path/http-token-salus", "config": "/abs/path/salus.yml" } }
```

* In the shared index it is refused, and it is never part of `all` or of a default search. The refusal
  also covers a shared collection under another name that the corpus map assigns to `salus`.
* A read (`read_doc`, `multi_read`, `list_dir`, `recent_docs`) that names no collection uses the key's
  first collection other than `salus`, and `salus` only when the key holds nothing else. A search must
  always name it: send `collections: ["salus"]`, also with a key that holds only `salus`.
* Inside that index every markdown note is readable, in any folder: a `repo: salus` tag, or a header
  that does not parse, refuses nothing there. The exemption belongs to the salus corpus of the named
  index, not to the key, so the tag still refuses a note in `luna` and in every other collection.
* The rest of the jail still applies: dot-folders (`.git`, `.claude`, `.obsidian`), symlinks that leave
  the root, non-markdown and oversized files are refused.
* The egress matrix admits one provider, `xai-grokbot`. Give the medical connector its own key with
  `--collections salus`, so revoking it leaves the Luna connector working. A key without `salus` gets
  the same answers about it as about a collection that does not exist.
* Send medical queries to that connector only: a query sent to the Luna connector reaches the shared
  daemon.

## Install

Build once, then run as a user service. The unit binds loopback only, mounts the home directory
read-only, leaves only the himmel state directory writable, and hides the user's session bus, the
systemd folder and `~/.ssh` from the service.

```bash
cd marketplace/plugins/luna-mcp
npm ci && npm run build

mkdir -p ~/.config/himmel ~/.local/state/himmel ~/.local/share/himmel
ln -sfn "$PWD" ~/.local/share/himmel/luna-mcp
cp systemd/luna-mcp.service ~/.config/systemd/user/luna-mcp.service
```

Create `~/.config/himmel/luna-mcp.env` (mode 0600) with the variables you need, for example:

```bash
HIMMEL_REPO=/path/to/your/himmel/checkout
LUNA_MCP_PUBLIC_URL=https://example-node.example-tailnet.ts.net/luna/mcp
```

The unit starts `/usr/bin/node`; point `ExecStart` at your node binary if it lives elsewhere. Then:

```bash
systemctl --user daemon-reload
systemctl --user enable --now luna-mcp.service
systemctl --user status luna-mcp.service
curl -sS http://127.0.0.1:8190/luna/health -H 'Host: example-node.example-tailnet.ts.net'
```

Expose it on the tailnet only (Funnel stays off):

```bash
tailscale serve --bg --set-path /luna http://127.0.0.1:8190/luna
tailscale funnel status
```

## Keys

`luna-mcp-keys` writes the key file (mode 0600, directory 0700). The plaintext key is printed once,
on `mint` and `rotate`, and is never stored; only its SHA-256 hash is.

```bash
npm run --silent keys -- mint --principal grokbot --provider xai-grokbot \
  --collections all --ttl 90d
npm run --silent keys -- mint --principal dots --provider openai-chatgpt \
  --collections luna-pa --ttl 90d
npm run --silent keys -- list
npm run --silent keys -- rotate <keyId> --ttl 90d --overlap 24h
npm run --silent keys -- revoke <keyId>
```

* `--collections all` expands to every collection in the QMD config except `salus`; a list such as
  `luna-pa` makes a Luna-only key. A name that is not in the QMD config is refused. `salus` is granted
  (and a key that holds it is rotated) only while a named index in `LUNA_MCP_INDEXES` defines it.
  A named-index collection is never part of `all`; add it by name, as in `--collections all,gmail`
  or `--collections gmail`.
* `--resource` defaults to `LUNA_MCP_PUBLIC_URL`; the key only works on that URL.
* `--roles` defaults to `reader`, the only role Stage 1 supports.
* `rotate` mints a successor with the same scope and shortens the old key to `--overlap`, so both work
  until the old one expires. `revoke` takes effect on the next call.
* `mint`, `revoke` and `rotate` take a lock file beside the key file (`<keys file>.lock`) for their
  whole read-modify-write, so two runs at once cannot undo each other's change. The lock is created
  exclusively and holds the owner's pid, host and start time. A busy lock is retried with a growing
  delay and then the command fails with "locked", naming the lock file and its pid. A lock is never
  taken over or removed automatically: if the pid is not running on this host the error says the lock
  is stale and tells you to delete that file yourself. The write itself is a temp file and a rename,
  mode 0600.

The record shape is `KeyRecord` in `src/auth.ts`; `luna-mcp-keys list --json` shows every field but the hash.
A record that does not parse is ignored, so a bad row can never widen access. A key file that is
missing, unreadable, malformed or group or world readable makes every request fail with 500.

## Audit log

One JSON line per call, allowed or denied; the fields are `AuditEntry` in `src/audit.ts`. A write
line has `purpose: luna-mcp-write` and adds `beforeSha256`, `afterSha256`, `toPath` and
`agentClaimed`. The log never holds a key, a query or a document body. If a line cannot be written,
the call is refused.

```bash
npm run --silent audit -- --tail 20
npm run --silent audit -- --verdict deny --principal grokbot
npm run --silent audit -- --tool read_doc --json
```

## Live smoke test (run on the station after install)

Use a real key from `mint`, and your own public URL in place of the placeholder.

```bash
BASE=https://example-node.example-tailnet.ts.net/luna
curl -sS "$BASE/health"

call() { curl -sS -X POST "$BASE/v1/ops/$1" -H "Authorization: Bearer $KEY" \
  -H 'Content-Type: application/json' -d "$2"; echo; }

call list_collections '{}'
call qmd_search '{"searches":[{"type":"lex","query":"qmd"}],"collections":["luna","himmel","jira-himmel"]}'
call read_doc '{"collection":"luna","path":"CLAUDE.md"}'
call read_doc '{"collection":"luna","path":".obsidian/plugins/x"}'
call list_dir '{"collection":"luna","dir":"sessions"}'
```

Expect: the three collections searched, the document read, then `403` for the dotfile and for
`sessions`. With a Luna-only key, `read_doc` on `himmel` must answer `collection_forbidden`. Then run
`npm run --silent audit -- --tail 10` to see the lines, `revoke` the key and repeat a call to see `401`.
For the MCP surface, send a JSON-RPC `tools/list` to `$BASE/mcp` with the same bearer key and an
`Accept: application/json, text/event-stream` header.

## Development

```bash
npm ci
npm test          # builds, runs the behaviour suites, then the static suite
```

`tests/*.test.ts` run against a fake QMD server on an ephemeral port and temporary vaults, with an
injected clock for expiry, rotation and rate limits and an injected abort signal for the timeout.
`tests/test-luna-mcp.sh` pins the dependency policy (v2 SDK only, exact pins), the systemd hardening
lines and the no-hard-coded-paths rule. The live QMD daemon is never contacted.
