### Phase 0 — Build vault index (run ONCE before the per-clip loop)

For a vault with N notes and K unprocessed clips, the Phase 4 (Related Notes) link-graph scan would be O(N·K) if done per-clip. Build a vault index once and re-use it for every clip:

1. Locate vault notes:
   ```bash
   find "<vault>" -name '*.md' -not -path '*/.obsidian/*' -not -path '*/Clippings/*' > /tmp/vault-notes.txt
   ```
2. Build a tag index. Parse frontmatter `tags:` blocks (both flow-style `tags: [a, b]` and block-style `tags:\n  - a\n  - b`). Store as `<tag> → [note-paths...]`. ALSO collect inline `#tag` tokens in note bodies — these are vault tags too.
3. Build a title index: `<note-title> → <note-path>` (titles come from the H1 of each note OR the `title:` frontmatter field OR the filename without extension).
4. Read `<vault>/_CLAUDE.md` (if present) and capture its **Folder Map** section — a dict of `<folder-name> → <purpose>`. This drives the Phase 5 daily-note fallback AND the Phase 6 promotion routing.
5. Read `<vault>/index.md` (if present) for vault context.

**Soft ceiling**: if `wc -l < /tmp/vault-notes.txt` > 1000, log a warning and set `LINK_GRAPH_SKIP=1`. Phase 4 then writes a `<!-- triage: vault too large (>1000 notes) for full link-graph scan; install claude-obsidian and use wiki-query for richer suggestions -->` comment instead of inferring Related Notes.
