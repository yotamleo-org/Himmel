---
allowed-tools: Bash, Glob, Grep, Read, WebFetch, Skill
description: Vault-first link reader — read the harvested luna clip for a URL before any live fetch. Never Grok. Use when a pasted link may already be clipped.
argument-hint: "<url>"
---

# /read-link <url>

Read a link vault-first. NEVER call Grok / x.ai / x_search.

## Steps

1. **Vault lookup (no network).** Run, from the himmel repo root:
   `node marketplace/plugins/obsidian-triage/tools/clip-lookup-cli.mjs "<url>"`
   Parse the single JSON line: `null`, or `{path,status,enriched}`.
   - If the command errors or prints `null` (no vault / no clip), treat as a MISS → go to step 4.

2. **Enriched hit → read it (STOP, no network).** If `enriched` is `true`:
   Read the clip at `path` (the lookup already returns an absolute path — do not
   prefix it with the vault root) and present TL;DR / key claims / sentiment from
   the clip body. Do not fetch anything.

3. **Thin hit → enrich, then read.** If a hit exists but `enriched` is `false`:
   - X url → **first** run `bash <plugin>/tools/ensure-deps.sh` (resolve `<plugin>` from the installed plugin root, matching harvest-clips.md — a repo-relative path fails in a cache-installed plugin, the very case this preflight exists for). It installs the `js-yaml` dep `fxtwitter-enrich.mjs` needs but `tools/.gitignore` keeps out of git — fast no-op when present, browser-download-free install when absent; needed only on this X-enrich path, not for a non-X url. **If it exits non-zero, STOP and report its remediation message — do NOT run the enricher** (it would just throw the `js-yaml` error). Only on success run `node <plugin>/tools/fxtwitter-enrich.mjs --vault <vault>` (browser-free, api.fxtwitter.com).
   - article → if the privacy gate passes, enrich via the harvest scrape chain (the free local headless rung; capped Firecrawl only when `FIRECRAWL_API_KEY` is set; see `HARVEST_SCRAPE_BACKEND` in harvest-clips.md), and when no rung could read the page, say plainly that it could not be read and why; otherwise present what the clip has and note it is `thin-body` (do not fabricate). A clip whose only text is a `## Summary` saying `Inferred from the source URL only` is thin: that summary is a guess from the URL, so say so and do not present it as the page's content.
   - Re-read the clip and present.

4. **Miss → live fetch (last resort).**
   - X url, while `~/.himmel/config.json` holds `egress.x_api_posts_per_month` → the user chose X's own interface: run `ensure-deps.sh` and the enricher as in step 3 against a freshly-filed clip. If either fails, say so and stop: no WebFetch, nothing goes to FxTwitter.
   - Any other X url → run `bash <plugin>/tools/ensure-deps.sh` first (as in step 3, `<plugin>` = installed plugin root — only before the `fxtwitter-enrich.mjs` option, not the WebFetch fallback). **If it exits non-zero, report the remediation and skip the enricher — fall through to the WebFetch option** (which needs no `js-yaml`). Otherwise run `node <plugin>/tools/fxtwitter-enrich.mjs` against a freshly-filed clip, OR WebFetch `https://api.fxtwitter.com/<handle>/status/<id>`.
   - article → WebFetch the URL (firecrawl only if enabled+gated).
   - YouTube url → run `/obsidian-triage:watch-youtube <url>` (cookieless transcript + optional `--visual` frames; never the vault plugin's `/youtube`, which needs a Gemini/Grok key).
   - repo url (github) → dispatch `obsidian-triage:luna-ingest`.
   - NEVER Grok. Present the result; optionally offer to file it as a clip so next time is vault-first.

## Hard rules
- Grok is never called.
- The lookup (step 1) makes no network call; only steps 3–4 may.
- No vault / no clip is normal for adopters — fall straight to step 4, never error.
