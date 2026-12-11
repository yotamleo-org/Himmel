**Phase 2 — G-1 privacy URL gate.**

Canonicalize the source URL (see Phase 3). Then check:

1. Deny if the URL matches any of (matching semantics below):
   - Exact hostname: `localhost`, `127.0.0.1`, `::1`.
   - **Host-suffix match (leading dot is the signal):** `.lan`, `.local`, `.internal`. A URL's hostname matches `.lan` iff it ends with the literal `.lan` AND has at least one preceding character — `app.lan` matches, `evil-lan.com` does NOT (the `-lan` doesn't have the leading-dot boundary). Implementation: `host == "lan" || host == *.lan` where `*` is one or more non-dot segments.
   - Private RFC 1918 ranges: `192.168.0.0/16`, `10.0.0.0/8`, `172.16.0.0/12`. CIDR semantics, not glob — `172.15.x.x` and `172.32.x.x` are public and should NOT match. <!-- leak-allow: private-lan-ip doc spec listing the RFC1918 ranges themselves -->
   - Any URL with basic-auth credentials in the userinfo component (`https://user:pass@host/`).
   - Any line in `<vault>/.harvest-deny` (one URL/glob pattern per line; `#` starts a comment). Glob semantics: `*` matches zero-or-more non-`/` characters; `**` matches across path segments. Pattern and URL are normalised before matching (scheme dropped, host lowercased with any trailing dot removed and IDNA-encoded, path percent-decoded with dot-segments resolved, empty path = `/`), and a line with no `/` is a host rule covering every path. A URL with a backslash anywhere, a `%XX` in the authority, a bracketed IPv6 literal, or any host that is not plain `[a-z0-9.-]` is refused for every backend and stamped like a deny, never decoded or repaired, because a scraper may read it as a different host.
2. Allow override only if the URL matches a line in `<vault>/.harvest-allow` (same glob semantics).

If denied:
- Frontmatter: set `harvest_status: refused_sensitivity`, `harvest_url_canonical: <canonical>`.
- Log `⊘ <clip> — skipped (sensitivity): <pattern that matched>`.
- State-file: append with `harvest_status: refused_sensitivity`.
- Continue.

**Phase 3 — URL canonicalization + dedup check.**

Apply canonicalization rules per domain (a shared `lib/url-canonical.sh` is planned — for MVP, inline these rules in the runbook):

| Domain | Rule |
|--------|------|
| `x.com` / `twitter.com` / `mobile.twitter.com` | host → `x.com`; keep path through `/status/<id>`; drop query string. |
| `youtube.com` / `youtu.be` | normalize to `youtube.com/watch?v=<id>`; drop other query params. |
| `github.com` | strip `/tree/<branch>` and trailing `/`; **keep** `/blob/<branch>/<path>` (one file is a distinct document from the repo root, so a file clip must not dedup away). Lowercase owner/repo. |
| `reddit.com` / `old.reddit.com` / `new.reddit.com` / other subdomain variants | host -> `www.reddit.com`; drop query/fragment + trailing slash; lowercase the `/r/<sub>` segment. `redd.it` short links are not resolved here. |
| Generic article | drop `utm_*`, `fbclid`, `gclid`, `ref=`, `source=`, `mc_cid`, `mc_eid`. |
| `medium.com` | drop `?source=`. |

Record `harvest_url_canonical: <canonical>` in frontmatter (Phase 5 placement).

**URL-canonical dedup check.** Scan other clips for the same `harvest_url_canonical:` value. If found AND the other clip has `harvest_status: ok`: skip with `⊘ <clip> — skipped (url-dedup): canonical URL matches [[Clippings/<other-clip>]]`. Frontmatter: `harvest_status: dedup`, `harvest_dedup_target: [[Clippings/<other-clip>]]`. State-file: `harvest_status: dedup`.
