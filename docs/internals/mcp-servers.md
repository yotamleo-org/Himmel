# MCP server and client inventory

Repository snapshot: 2026-10-07, slice 1 of the v2 migration; the tasks and
elicitation section was added 2026-10-24. The v2 migration target was
protocol revision **2025-11-25** and the split TypeScript SDK at exact stable
**2.4.0**. The parent ticket's alpha warning is stale: the npm registry lists
stable 2.0.0 through 2.4.0. Protocol revision and SDK major are independent;
v1 can already negotiate 2025-11-25. The revision each server negotiates today
and the revision new work targets are in
[Negotiated revision per server](#negotiated-revision-per-server).

The inventory covers tracked manifests, npm and Bun lockfiles, SDK imports,
vendored bundles, MCP launch configurations and the policy registry. Runtime
user configuration and upstream server source are not shipped here: **unknown**
is not a compliance claim. Policy counts below are *enumerated policy tools*,
not a live `tools/list`; aliases share one implementation. The first four
production implementations have source-derived counts instead.

| Server / client | Owner and repository evidence | SDK version | Transport | Tool count | Migration risk / disposition |
|---|---|---|---|---|---|
| `luna-correlate` server | `marketplace/plugins/luna-correlate/{package.json,bun.lock,server.ts,.mcp.json}` | Before: monolith 1.32.1; pilot target: split server **2.4.0** | stdio, Bun | **5** | Low: low-level handlers retain JSON schemas, custom validation and text/error output. Exact pin; regression initializes, lists tools, calls offline `series.load`, rejects bad arguments/unknown tools and checks EOF. |
| `jira` server | `scripts/jira/{package.json,package-lock.json,src/mcp.ts}`; CLI `mcp` verb | Before: monolith 1.32.1; now split server **2.4.0** (spec 2025-11-25) | stdio, Node | **14** | Migrated, low-level `Server` kept: Jira writes, attachments, transition and roadmap dispatch and typed errors unchanged. |
| `telegram` server | `marketplace/plugins/telegram-himmel/{package.json,bun.lock,server.ts,.mcp.json}` | Before: monolith 1.32.1; now split server **2.4.0** | stdio, Bun; Telegram network I/O is not MCP transport | **4** | Migrated, low-level `Server` kept: tools, schemas, notifications, poller gate and EOF shutdown unchanged. `tests/stdio.test.ts` drives a non-owner session with a dummy token and a dead proxy, no live bot. |
| Obsidian Local REST API embedded server | `templates/luna-second-brain/.obsidian/plugins/obsidian-local-rest-api/{main.js,manifest.json}`; plugin **5.6.0** | Already split `@modelcontextprotocol/server`, `core`, `node` bundle; exact SDK release **not recorded** | Streamable HTTP (`NodeStreamableHTTPServerTransport`), sessionful/sessionless | **17** base + **2** signed-URL tools + **1** event-listener tool when enabled; extensions can add more | Medium: already v2 API (`McpServer.registerTool`, Standard Schema adapter). Re-vendor upstream, do not codemod compiled bundle; unknown exact pin needs upstream evidence. |
| `fake-mcp` test server | `scripts/testing/fixtures/fake-mcp-server.mjs` | **None**, handwritten JSON-RPC | newline-delimited stdio, Node | **1** (`fake_echo`) | No dependency migration. Credential-free fixture echoes requested protocol; default 2025-06-18 is not a supported-version negotiation implementation. |
| stdio regression test client | `marketplace/plugins/luna-correlate/tests/stdio.test.ts` | **None**, handwritten JSON-RPC test client | stdio subprocess | Calls the pilot's 5-tool list | No SDK object crossing. Uses literal 2025-11-25 initialize and offline fixtures. |
| Claude Code / Codex harness clients | `scripts/mcp/build-mcp-profiles.mjs`, `scripts/lanes/plugin-profiles.json`, `scripts/codex/` | External binaries; no in-repo SDK client imports | Configured stdio / HTTP | Server-dependent | Generated config is not an SDK client implementation. Upgrade client binaries separately; do not infer SDK from CLI version. |
| `qmd` / `plugin_qmd_qmd` | `marketplace/plugins/qmd/.mcp.json`, policy registry | External service, exact SDK **unknown** | HTTP `http://localhost:8181/mcp` | **4** policy entries | External package upgrade, not a repo codemod. Plugin and user registrations alias the same service. |
| `shadcn` / `plugin_shadcn-mcp_shadcn` | `marketplace/plugins/shadcn-mcp/.mcp.json` | External `shadcn@4.21.0`; SDK **unknown** | stdio (`npx … mcp`) | **7** policy entries | Pin is application version, not SDK version; upstream dependency audit needed. |
| `playwright` / `plugin_playwright_playwright` | `scripts/lanes/plugin-profiles.json` `mcpCatalog`; profile generator; policy registry | External `@playwright/mcp@0.0.83` in worker-e2e; generator fallback uses `@latest`; SDK **unknown** | stdio (`npx`) | **25** policy entries | Browser side effects; audit upstream and resolve mutable fallback separately. |
| `chrome-devtools` | `scripts/mcp/build-mcp-profiles.mjs`, `.claude/mcp-profiles/profiles.json` | External `chrome-devtools-mcp@latest`; SDK **unknown** | stdio (`npx`) | **Unknown**, not enumerated | Mutable upstream/browser tooling; no source codemod here. |
| `context7` / remote / plugin / `claude_ai_Context7` | Profile generator, profile definitions, policy registry | Hosted or external plugin; SDK **unknown** | Remote HTTP `https://mcp.context7.com/mcp` for generator; connector/plugin transport not recorded | **2** policy entries each | Hosted service cannot be migrated by this repo; query text egress remains governed by policy. |
| `obsidian-vault` | Profile definitions, policy registry | External `mcp-obsidian`, Python SDK exact version **unknown** | Local server; on demand via the `vault` profile (spec in the on-demand registry, not `~/.claude.json`) | **15** policy entries | REST API compatibility and vault-write safety; separate from embedded Obsidian server above. |
| `graphify` | Installer/upstream registration, policy registry | External Python graphify/MCP dependency; exact SDK **unknown** | Local graph server; on demand via the `graph` profile (installer registers it in the on-demand registry, not `~/.claude.json`) | **10** policy entries | Python service is outside TS codemod scope; preserve graph/data routing. |
| `onepassword` | `.claude/mcp-profiles/profiles.json` | User-scope external SDK **unknown** | Resolved from user configuration | **Unknown**, not enumerated | Secrets integration; operator-owned upgrade, not a repo migration. |
| `tokensave` | Policy registry and fleet cleanup references | External SDK **unknown** | Local service; transport not pinned here | **6** policy entries | External code-index server, no implementation in tracked source. |
| `himmelprobe` | Policy registry | **Unknown**; no tracked implementation found | Not recorded | **1** policy entry | Registry entry alone is not evidence of an installed server. |
| `claude_ai_Atlassian_MCP` / `plugin_atlassian_atlassian` | Policy registry | Hosted / external SDK **unknown** | Connector/plugin transport not recorded | **7** connector policy entries; plugin unenumerated | Prefer Jira CLI; hosted/backend policy is independent of SDK migration. |
| `claude_ai_Claude_Docs` | Policy registry | Hosted SDK **unknown** | Connector transport not recorded | **8** policy entries | Provider-owned; no local codemod. |
| `claude_ai_Gmail` | Policy registry | Hosted SDK **unknown** | Connector transport not recorded | **30** policy entries | Provider-owned; sending/deleting policy unchanged. |
| `claude_ai_Google_Calendar` | Policy registry | Hosted SDK **unknown** | Connector transport not recorded | **9** policy entries | Provider-owned; no local codemod. |
| `claude_ai_Google_Drive` | Policy registry | Hosted SDK **unknown** | Connector transport not recorded | **11** policy entries | Provider-owned; sharing/deleting policy unchanged. |
| `claude-in-chrome` | Policy registry | External SDK **unknown** | Browser integration; transport not pinned here | **11** policy entries | Operator browser and arbitrary-JS surface; no local source migration. |
| `plugin_builder-visual_agent-native-dispatch` | Policy registry | Hosted Builder.io SDK **unknown** | Hosted transport not recorded | **Unknown**, unenumerated | Provider-owned; egress guard remains authoritative. |
| `t3-code` / `t3_code` / `t3_code_direct` | Not ours: T3 Code's own MCP server (Claude and Antigravity send `t3-code`, Codex the other two); policy registry | External T3 Code app, SDK **unknown** | Registered by T3 per session; transport not pinned here | **18** policy entries each, the pull-request tools only; every other T3 tool is `unlisted-tool` (observe) | Vendor-owned. `guard-t3-thread-tools.sh` refuses `pull_request_create`, `pull_request_review` and `pull_request_merge` (rule `t3-pr-route`, [T3 tool call rules](t3-tool-call-rules.md#pull-request-tools)); the policy row only classes the calls, and the registry owns the count. |
| `easel` | Not ours: a built-in plugin of the Claude Code binary, see [Runtime-registered servers](#runtime-registered-servers-easel); policy registry | Not applicable, no tracked implementation | In-process, registered through `$.tool.register` | **1** policy entry (`chart`) | Vendor-owned; the policy row only classes the call. Not configured by the operator. |
| `himmel-bus` server | Implemented: `marketplace/plugins/himmel-bus/server/index.mjs` | Split server/client **2.4.0** (exact pin) | stdio, Node | **2** (`send`, `read`) | New-on-v2, not a remaining v1 migration. |

## Runtime-registered servers (easel)

A session lists tools as `mcp__easel__chart` with the server instruction
"Tools registered by the cc-plugin-easel plugin through $.tool.register".
Source (checked 2026-10-29 against Claude Code 2.1.312): **`cc-plugin-easel`
is a built-in plugin compiled into the Claude Code binary**, not a file anyone
configured. It sits beside `cc-plugin-mermaid`, `cc-plugin-diff`,
`cc-plugin-plugin-authoring` and other `cc-plugin-*` names found in the binary,
and its description reads "Draws charts in the transcript: a chart tool for
Claude, and automatic charts for MCP results that are metrics over time".

- It is absent from `mcpServers` in `~/.claude.json`, from any project `.mcp.json`,
  and from `~/.claude/plugins/installed_plugins.json`; that is why a file search finds nothing.
- Availability is decided inside the binary: a server-side feature flag
  (`tengu_joyful_otter`), Linux or macOS only, and off under HIPAA or ZDR
  organizations. The operator does not set the flag.
- Its plugin options are `autoCharts` (default on: draw a chart under an MCP result
  that is metrics over time) and `autoChartSkip` (comma-separated MCP servers that never
  get an auto chart).
- Policy: `scripts/guardrails/mcp-policy.json` has a `servers.easel` row, `chart` classed
  `read` (it draws, no state change), egress `local`. Unlisted easel tools record
  `unlisted-tool`.
- To turn it off: **unverified** here. The policy hook runs in observe mode and
  does not block it; a permission `deny` rule on `mcp__easel__chart` is the standard
  Claude Code mechanism, not tested against this tool.

`bash scripts/himmel-doctor.sh --only C82` lists every MCP server entry with its
source layer: user config (`~/.claude.json` `mcpServers`), the local project config
(`~/.claude.json` `projects.<this repo>.mcpServers`), project `.mcp.json`, an
enabled plugin's `.mcp.json` (the version `installed_plugins.json` pins), the himmel lane catalog (`scripts/lanes/plugin-profiles.json`
`mcpCatalog`) and runtime built-ins such as easel. For each server entry it reads the name only, never its command, arguments or env values (it also reads the `enabledPlugins` flags and plugin install paths to find the enabled plugins' manifests).

## Negotiated revision per server

Read from source and installed packages on 2026-12-02, then checked live on
2026-12-10 where a server could be reached. "Negotiates" means the revision the
server answers when Claude Code asks for 2026-07-28.

How it was read, 2026-12-10:

- Where a Claude Code session loads the server, the revision is the
  `negotiatedProtocolVersion` line in that session's connection log,
  `~/.cache/claude-cli-nodejs/<project>/mcp-logs-<server>/`.
- Where no session loads it, a direct stdio probe sent both `initialize` and
  `server/discover`. Both are needed: a 2026-07-28 client discovers with
  `server/discover` and never sends `initialize`, so only the discover reply
  shows whether a server speaks 2026-07-28.
- A server that no session loads and that must not be started twice (telegram)
  is read from code only, and the table says so.

How the TypeScript SDK 2.4.0 decides, read in `@modelcontextprotocol/core` and
`@modelcontextprotocol/server` 2.4.0 under `node_modules`:

- The default `SUPPORTED_PROTOCOL_VERSIONS` is `2025-11-25`, `2025-06-18`,
  `2025-03-26`, `2024-11-05`, `2024-10-07`: no 2026-07-28.
- `Server._oninitialize` answers only from the pre-2026-07-28 part of that list:
  the client's revision if listed, else the first listed, `2025-11-25`.
- Only the SDK entries `createMcpHandler` (HTTP) and `serveStdio` add
  2026-07-28. A server wired as `connect(new StdioServerTransport())` with the
  default list never serves it; no first-party server passes its own
  `supportedProtocolVersions`.

| Server | Channel | SDK and entry | Negotiated revision | Source read |
|---|---|---|---|---|
| `telegram` (telegram-himmel) | **Yes**: declares `claude/channel` and `claude/channel/permission` under `experimental` | Server 2.4.0 (`bun.lock`); low-level `Server`, `connect(new StdioServerTransport())` | **2025-11-25** | `marketplace/plugins/telegram-himmel/server.ts` L349-L356, L596. **Read from code, not live**: the plugin is disabled on this station, so no session loads it. The live bridge is the standalone `scripts/telegram` poller, and one poller may run per bot token, so a second server was not started just to read it |
| `himmel-bus` | No | Server 2.4.0 (`package-lock.json`); `McpServer`, `StdioServerTransport` | **2025-11-25**, read live in a Claude Code session log | `marketplace/plugins/himmel-bus/server/index.mjs` L149, L172 |
| `jira` | No | Server 2.4.0 (`package-lock.json`); low-level `Server`, `StdioServerTransport` | **2025-11-25**; not registered on this station | `scripts/jira/src/mcp.ts` L324, L352-L353 |
| `luna-correlate` | No | Server 2.4.0 (`bun.lock`); low-level `Server`, `StdioServerTransport` | **2025-11-25**, read live by stdio probe: `initialize` answers 2025-11-25 and `server/discover` answers "Method not found". The plugin is disabled on this station, so no session loads it | `marketplace/plugins/luna-correlate/server.ts` L191, L220 |
| `luna-mcp` | No | Server 2.4.0 (`package-lock.json`); `createMcpHandler`, Streamable HTTP | **2026-07-28** to a client that asks for it, else the 2025 era; its clients are outside assistants, not Claude Code | `marketplace/plugins/luna-mcp/src/server.ts` L7, L164, L177 |
| `qmd` (fork) | No | Server 2.4.0 (fork `package.json` and `node_modules`, fork HEAD of 2026-11-28); `createMcpHandler` and `serveStdio` | **2026-07-28**, read live in a Claude Code session log. On this station Claude Code connects over HTTP (`localhost:8181/mcp`), not stdio. Its header reads "Speaks MCP spec 2026-07-28 (stateless, no initialize handshake) and dual-speaks 2025-era clients" | `~/.himmel/qmd-fork/src/mcp/server.ts` L1-L17, L2097 |
| `graphify` | No `claude/channel` string in the installed package | Python `mcp` 2.3.0 in the `graphifyy` uv tool; its default list includes 2026-07-28 | **2026-07-28** to a client that asks (`server/discover` answers `supportedVersions: ["2026-07-28"]`); a plain `initialize` gets 2025-11-25. Read live by stdio probe of `graphify.serve` 0.9.106+himmel.1, and in the last session log, 2026-11-03. graphify is no longer registered as a Claude Code MCP server on this station: the plugin ships skills only | `mcp_types/version.py` L41-L44 in that tool |
| `obsidian-vault` | Unverified | External `mcp-obsidian`; not installed where read | **Unknown** | none |
| Obsidian Local REST API embedded server | Unverified | Split v2 bundle, exact SDK unknown | **Unknown** | none |
| External and hosted servers in the inventory above | Unverified | SDK unknown | **Unknown** | none |

## Revision to target

**New MCP work targets revision 2026-07-28, except a channel server, which stays
on the 2025-11-25 handshake.** Claude Code's v2 runtime is built on TypeScript
SDK 2.0, asks stdio servers for 2026-07-28 by default, and turns a call into an
MCP task only on a 2026-07-28 connection. Quoted from
[code.claude.com/docs/en/mcp.md](https://code.claude.com/docs/en/mcp.md),
fetched 2026-12-02:

- "The v2 runtime is the same code on MCP TypeScript SDK 2.0, which adds MCP
  protocol revision 2026-07-28."
- "Claude Code asks stdio servers for that revision by default."
- "The server is an HTTP, stdio, or claude.ai connector server connected on
  protocol revision 2026-07-28."

**Channel caveat, the Telegram bridge.** The same page says: "On the v2 runtime,
a channel server that negotiates MCP protocol revision 2026-07-28 can't deliver
channel messages, so Claude Code doesn't register it as a channel." and "A
channel server that doesn't support that revision connects on the earlier
handshake and registers as before." The `telegram` server is a channel and
negotiates 2025-11-25 by code, so it still registers by code. This was not read
live: the plugin is disabled on this station and the live bridge is the
standalone `scripts/telegram` poller. Moving it to `serveStdio`
or adding 2026-07-28 to its supported revisions would stop Telegram messages
reaching the session. The page also names `MCP_PROTOCOL_NEGOTIATION=legacy`,
which keeps every server, not only the channel, on the earlier handshake.

Not verified: the `telegram` revision comes from code only, because the plugin is
disabled on this station and a second server may not be started; the `jira`,
`luna-mcp`, `obsidian-vault`, Obsidian and external rows were not read live;
whether this station's sessions run the v2 runtime was not checked; the fetch
tool gave no timestamp, the date is the session date; the middle of the vendor
page was read as a summary only.

## Tasks and elicitation (protocol 2026-07-28)

Target row: protocol revision **2026-07-28** adds tasks and elicitation. The
2026-10-24 audit recorded that tasks need a 2026-07-28 connection and a Claude
Code client of **2.1.304** or later (this station runs 2.1.310); neither is
verified against the specification here. 2026-07-28 is now the target for new
work, see [Revision to target](#revision-to-target). Nothing here is a
live probe: a cell is **unverified** unless a source file is named. The "No"
cells mean the inspected local source does not use tasks or the 2026-07-28
input-required elicitation flow; external and hosted servers stay unverified.

| Server | Tasks | Elicitation | Evidence |
|---|---|---|---|
| `qmd` (fork) | Possible: SDK 2.4.0 bundles 2026-07-28 code; not yet returned from a query | Unverified | A query returning a task is not yet verified |
| `himmel-bus` | No: `send` and `read` are plain calls | No | `marketplace/plugins/himmel-bus/server/index.mjs`, SDK 2.4.0 |
| `jira` MCP | No: 14 plain tool calls | No | `scripts/jira/src/mcp.ts`, SDK 2.4.0; not registered on this station |
| `luna-correlate` | No: 5 plain tool calls | No | `marketplace/plugins/luna-correlate/server.ts`, SDK 2.4.0 |
| `graphify` MCP | Unverified | Unverified | External Python server, SDK unknown |
| `obsidian-vault` | Unverified; pins mcp 1.28.1 (v1), so unlikely | Unverified | External `mcp-obsidian` |
| `context7` | Unverified | Unverified | Hosted service |
| Atlassian | Unverified | Unverified | Hosted connector or plugin; prefer the Jira CLI |

### Blockers

- Per the audit, a subagent's MCP calls do not become tasks; whether a server may still create one depends on the client advertising task support and the server's decision, which is unverified here.
- Per the audit, `claude -p` without `--output-format stream-json` gets no tasks; this is unverified against the Claude CLI reference.
- `claude --bg` and third-party-provider sessions are pending the worker launch-mode probe.

## Pilot migration

The official `@modelcontextprotocol/codemod@2.3.1 v1-to-v2 .` is run at the
pilot package root, first with `--dry-run`. It replaces the server/stdio
imports and schema-constant handler registration with literal method names
(`tools/list`, `tools/call`). Keep the low-level `Server`: replacing it with
high-level `McpServer.registerTool` would also change schema validation and
unknown-tool error dispatch, contrary to this pilot's behavior-preservation
contract. The five JSON schemas and business logic remain unchanged.

The codemod emits a caret dependency; tighten it to exact **2.4.0**, regenerate
`bun.lock`, and remove the v1 monolith only after no imports remain. The plugin
manifest carries its own version
(`marketplace/plugins/luna-correlate/.claude-plugin/plugin.json`); the existing
wire server identity is intentionally unchanged. Tests use no client SDK and never pass objects
between SDK majors. Startup always refreshes dependencies with
`bun install --frozen-lockfile --no-summary`, sending installer diagnostics to
stderr so stdout remains JSON-RPC-only. An existing `node_modules` directory
is not evidence that the new dependency is installed. The stdio regression
starts an isolated package with an existing but empty dependency directory.
Dependency installation may contact the package registry; it is separate from
tool egress. Only `factors.cache` retains the existing public-network tool path;
the new stdio test calls no network tool.

## Staged completion

- Jira CLI server migration (done, #2140).
- telegram-himmel server migration (done, #2144).
- Doctor/CI lint against new v1 dependencies/imports, with
  explicit vendored/external policy (done, see below).

## The v1 gate

`bash scripts/lint/check-mcp-sdk-v1.sh` refuses a tracked `package.json`
dependency on, a lockfile entry for (npm, bun, yarn, pnpm; direct or
transitive), or an import/require of `@modelcontextprotocol/sdk`. It runs as
the `no-mcp-sdk-v1` pre-commit hook, as doctor row **C58-mcp-sdk-v1** (WARN),
and `scripts/lint/test-check-mcp-sdk-v1.sh` runs it on the real tree in the
shell suite. Every first-party server is already on v2, so the gate is global.

Vendored third-party bundles (`*/.obsidian/plugins/*`) are not scanned as
source: a bundle embedding the v1 monolith is refused, and one embedding the
v2 packages prints a NOTE that its exact version is unknown. Externally
configured servers (npx, hosted, `.mcp.json`) are not scanned; the gate prints
a NOTE saying so. Neither is ever reported as compliant.

Slice 1 does not complete the migration. Exact unknown external/bundled versions are not
silently counted as compliant.

## Reproduce the inventory

From the repository root, inspect `git grep -n @modelcontextprotocol/` and
`git ls-files '*package.json' '*bun.lock' '*package-lock.json' '*mcp*'`.
Read the embedded bundle's `node_modules/@modelcontextprotocol/…` comments,
`this.tool` registrations, and HTTP transport construction; do not execute it
outside Obsidian. Cross-check `.mcp.json`, `.claude/mcp-profiles/profiles.json`,
`scripts/mcp/build-mcp-profiles.mjs`, `scripts/lanes/plugin-profiles.json` and
`scripts/guardrails/mcp-policy.json`. There are no tracked production TS SDK
client imports at this snapshot.

Run the pilot through `bash scripts/plugin-test.sh luna-correlate`, which
bootstraps dependencies before `bun test`. Record actual RED/GREEN evidence in
the PR/handover; this inventory is not a claim that an unrun test passed.

References: [official v1-to-v2 migration guide](https://github.com/modelcontextprotocol/typescript-sdk/blob/main/docs/migration/upgrade-to-v2.md),
[server package registry](https://www.npmjs.com/package/@modelcontextprotocol/server),
[MCP specification 2025-11-25](https://modelcontextprotocol.io/specification/2025-11-25).
