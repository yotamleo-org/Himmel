# obsidian-triage tools/

Batch tooling for the obsidian-triage plugin. Several flavors:

- **Pure-Python harvest** (`harvest-clip-body-batch.py`) — marks clip-body harvest
  frontmatter and fetches the page text of a thin **article/web** clip (X/github/
  youtube/instagram excluded — owned by their own paths) with no flag: the free
  rung of the scrape chain (local headless), written as a
  `## Harvested content` section (`harvest_skill` names the rung). Bounded:
  `--fetch-budget N` / `HARVEST_FETCH_BUDGET` (default 20) caps the clips fetched per run,
  one unit per clip however many rungs of the chain it tries, failures included; a failed, empty or capped fetch stays a retryable partial. A
  partial that triage already moved to `_evidence/` is retried there, up to the
  defer count of 5, when the run would reprocess it (never stamped, a clip-body
  thin stamp, a backend-stamped junk text, or a youtube-scrapling clip a re-flag
  turned back to partial: that one keeps `harvested_at`, is fetched again through
  the YouTube helper, and its `## Harvested content` section is replaced, not
  repeated; a miss counts toward the same bound). A `## Summary` carrying `Inferred from the source URL only` is
  not page text, and an Instagram clip is judged by its media rule, so neither is
  stamped `ok` over nothing. Opt-in `--firecrawl-thin` adds the paid firecrawl
  `/v2/scrape` rung (`harvest_skill: firecrawl`; `--firecrawl-budget N`, default 20;
  needs `FIRECRAWL_API_KEY`, opt. `FIRECRAWL_BASE_URL`). Re-screens fetched text
  for injection. At the end of the run a small Claude model looks at each page that is
  new in this run for hidden orders to an AI (`lib/page_look.py`): it runs on the Claude
  plan with no tools, can only add `harvest_flag: injection-suspect`, and writes
  `harvest_look: orders`, `clean` or `not-looked-at` (tried again on the next run). Pages in
  a private folder or with a private address (listed in `<vault>/.harvest-deny`, a private
  network, a login in it) are not sent, and neither are pages harvested before. `HARVEST_PAGE_LOOK=off` turns it off. From a freshly fetched page, paragraphs that are wholly script or
  style elements or serialized page state are cut, and so is a docs site's data dump
  on the last line (`lib/render_data.py`); a page left
  with at most 80 words, and more cut than left, is a retryable partial. A harvest run
  changes no stored clip. `--strip-render-data` lists the stored clips whose fetched
  text holds such data and writes nothing; `--apply` cuts it, saving each original
  under `$LUNA_STATE_DIR/clip-backups/` (else `$XDG_STATE_HOME/luna/`, else
  `~/.local/state/luna/`) first, and `<vault> --restore <dir>` puts one run's
  originals back unless a note changed since (`--dry-run` only lists them); a note
deleted or moved since stays gone. A note is replaced by hard link, so a folder
that cannot hold hard links is left untouched and named. The
  fetched text ends at a `## Source` link to the clip's own address; a note without
  that is named and left alone. A save that collides with the write stays in the
  note or in the replaced file, and then the message says where. The replaced file
  itself is never deleted: it moves to `replaced/` in that run's backup folder,
  or stays beside the note when that folder is on another disk.
  Tests: `tests/test-firecrawl-thin.{sh,py}`, `tests/test-harvest-thinness.sh`,
  `tests/test-scrape-backends.{sh,py}`.
- **fxtwitter enricher** (`fxtwitter-enrich.mjs`) — **default X path**
  (the fast path for public tweets). Browser-free + auth-free; hits `api.fxtwitter.com`. Handles
  plain tweets, long tweets (`is_note_tweet`), X Articles (Draft.js
  blocks → markdown), and quote-tweet context. Use this for X clips.
- **X's own interface** (`lib/x-api.mjs`) — not open yet: Himmel's list of who may
  receive what has no line for it, so it refuses. With that line, a user picks it with
  `himmelctl config set egress.x_api_posts_per_month <number>` in an own terminal; the
  number is the most posts that may be paid for in a month, and without it the FxTwitter
  path stays. It needs the user's own key `X_API_BEARER_TOKEN`, sends only the number of
  the post, and never reads for a health vault. Each request is one line in
  `~/.himmel/state/x-api-ledger.jsonl`. Nothing is asked of FxTwitter then, so a clip has
  no thread, no quoted post, no comments and no article text, and `enrichment_left_out` in the note
  says so. An installed copy of the plugin finds Himmel's list through `HIMMEL_REPO`. Tests: `tests/test-x-api.sh`.
- **Instagram embed enricher** (`ig-embed-enrich.mjs`) — **no-login Instagram
  path**. Browser-free + auth-free; fetches the public
  `/embed/captioned/` endpoint. Handles `p`, `reel`/`reels`, and `tv` URLs.
  Extracts author + caption + poster image URL. Login-walled / removed posts
  set `enrichment_status: failed` and are left for the planned authenticated
  rung (`playwright-crawl-ig.mjs`, not yet implemented). Use this for
  Instagram clips; escalate to that rung for failed clips.
- **YouTube crawler** (`playwright-crawl-youtube.mjs`) — the thin-body crawl. Since
  the Scrapling-first change it runs `yt-scrapling-meta.py` with NO cookie (metadata +
  description via Scrapling in `~/.himmel/scrapling-venv`, transcript via
  `yt-dlp` subtitles, `crawl_skill: scrapling-youtube`). Removing the cookie paths retired
  the logged-in Playwright fallback, `playwright-crawl-x.mjs`,
  `playwright-auth-save.mjs` and the cookie-backed X thread enricher: no tool here sends
  a cookie.
- **Reddit reader** (`reddit-scrapling.py`) — the post, the author's comments (each
  below the comment it answers) and the 15 most liked of the others, from one plain
  Scrapling fetch of the public page: no cookie, no browser. The page carries about 25
  comments; a last line says how many are missing. The harvest's `local-headless` rung
  uses it for every address of a Reddit post and for the app's share links (`/s/`);
  `redd.it` links are not resolved.
  Tests: `tests/test-reddit-scrapling.sh`.
- **Dedup sweep** (`dedup-sweep.mjs`) — URL-canonical +
  content-hash dupe detection across a luna-style vault. Mutates
  frontmatter only (G-3 body-identity). See "Dedup sweep" section below.
- **Follow-list scorer** (`follow-list-score.mjs`) — Three-stage
  evidence-first scorer for the X/Twitter follow list
  (`ai-x-follow-list.md`): a pure-code `gather` stage collects verifiable
  evidence per handle, a manual Claude judge pass scores it against a
  pinned charter, and a pure-code `assemble` stage deterministically tiers
  + writes the list. See "Follow-list scorer" section below.

Shared URL canonicalisation lives in `lib/url-canonical.mjs` — single
source of truth consumed by `dedup-sweep.mjs`. Mirrors the per-domain
rules already inlined in `harvest-clip-body-batch.py` (Phase 3).

## fxtwitter enricher (default X path)

No auth, no browser. Just bun + a network connection.

```bash
cd marketplace/plugins/obsidian-triage/tools
bun install   # one-time
bun fxtwitter-enrich.mjs --vault ~/Documents/luna --limit 5 --dry-run
# Inspect output. When happy, drop --dry-run:
bun fxtwitter-enrich.mjs --vault ~/Documents/luna
```

### Eligibility (relaxed for pre-triage body-fill of Telegram clips)

An X clip is enriched when it has no `enriched_at:` AND is **either**
`processed: true` **or** has a *thin body* (no real tweet text — the
telegram bare-URL stub case). The original `processed:`-only gate ran enrich
as a post-triage stage; the relaxed gate lets enrich run **between harvest and
triage** so a thin telegram stub is body-filled BEFORE its first triage pass
(tags land on a rich body, no re-triage needed). See the pipeline ordering in
the plugin README.

### What gets touched

For each eligible X clip, the script:

1. Canonicalises the source URL (`twitter.com → x.com`, drops `mobile./www.`).
   The anonymized `x.com/i/status/<id>` form (telegram forwards) resolves on
   fxtwitter just like a `/<user>/status/<id>` URL.
2. Fetches `https://api.fxtwitter.com/<user>/status/<id>` (1s rate-limit).
3. Adds frontmatter:
   ```yaml
   enriched_at: 2026-05-27
   enrichment_source: fxtwitter
   enrichment_status: ok | partial | failed
   tweet_stats: { replies: N, retweets: N, quotes: N, likes: N, views: N }
   tweet_is_note: true|false
   tweet_is_article: true|false
   tweet_has_quote: true|false
   author: ["@<screen_name>"]   # only when the clip had no author (i/status de-anon)
   title: <text excerpt>        # only when the clip title was a telegram bare-URL placeholder
   last_error: <only on partial/failure>
   ```
4. For **X Articles** (Draft.js content): converts blocks → markdown and
   appends as `## Crawled content` body section.
5. For **quote tweets**: appends `## Crawled content` with the quoted
   tweet text + author + url — **and**, when the clip body is thin, the
   clipped author's OWN text as `## The Idea` first, through the same
   body-fill + injection re-screen path as item 6 (the chooser
   used to be exclusive, so a quote tweet recorded only the *quoted* author's
   words and dropped its own — an entire long-form note for `is_note_tweet`).
   A quoted post with no prose of its own (an X Article, or media with a bare
   `t.co` stand-in for its text) renders the article title + preview, or a
   `_(quoted media: N item(s))_` marker — never a bare shortener URL. The
   forbidden thing is the SHORTENER, not the URL: a URL-only quote with no
   article or media metadata keeps its link, and only a bare `t.co` (which
   carries nothing on its own) degrades to `_(no quote text)_`.
6. **Thin plain/note tweets (telegram stubs):** inserts a `## The Idea`
   section built from `tweet.text` (before `## Source`) + de-anonymizes
   `author`/`title`. A non-thin plain tweet (body already has the harvested raw
   text) stays **frontmatter-only**, as before.
7. **Backfill re-triage reset:** when a body-fill happens on a clip that was
   ALREADY `processed: true` (the legacy backlog), the enrich clears
   `processed:`/`triaged_at:` and strips the triage-authored `## Promotion
   candidate` section so the next `/triage-clips` re-tags the now-rich clip
   cleanly. Fires only on the thin→filled transition, at most once per clip.
8. **Injection re-screen:** a body-filled clip's new (untrusted)
   `## The Idea` text is re-screened via `harvest-clip-body-batch.py
   --scan-only`; on a hit the clip gets `harvest_flag: injection-suspect`
   (fail-closed → `screen-error` if the screener can't run). Flag-only.

**Media-only tweets** (no caption text, just photo/video) → `enrichment_status:
partial`, `last_error: media_only`, marker written (no retry — text-less by
nature; the video rung owns them). A *transient* fetch failure writes no marker
and retries next run.

G-3 invariant + YAML parse-validate + revert-on-failure all match the
playwright crawler contract. Re-runs skip clips with `enriched_at:`.

Also runs **inline** at telegram-clip filing time: `telegram-clip.mjs` calls
the enricher (best-effort, swallowed on failure) after writing a tweet clip, so
group links are usually born rich without waiting for the pipeline pass.

### Draft.js → markdown coverage

Block types: `unstyled`, `header-one..six`, `unordered-list-item`,
`ordered-list-item` (with auto-counter), `blockquote`, `code-block`,
`atomic`. Unknown types fall back to plain text.

Inline styles: `BOLD` (`**`), `ITALIC` (`*`), `CODE` (`` ` ``). Other
styles (`UNDERLINE`, `STRIKETHROUGH`) pass through as plain text.

Entities: `LINK` → `[text](url)` (http/https only). X Article `entityMap` is a
list of `{key, value}` pairs and is read by key. `atomic` blocks render their
embed: `MEDIA` → `![Image](…)`, `[Video](…)` or `[GIF](…)` from
`article.media_entities`; `TWEET` → `[Embedded post](…)`; `DIVIDER` → `---`;
`MARKDOWN` → a fenced block. The article's cover leads the section, and its
headings are demoted below the clip's `##` sections. Other entity types pass
through as text.

### Known limitations

- **Threads**. For a tweet with
  `replies > 0` the enricher reads the keyless `/2/thread/<id>` answer (one
  extra request, at the 1 s rate) and writes a `## Thread` section: EVERY post
  by the clipped author in that thread, in order (not only a run from post 1),
  plus up to `THREAD_MAX_LINKED_REPLIES` (5) replies by other authors that carry
  a URL. Each post is labelled `**@handle**` (`author` or `reply with link`) and
  blockquoted, so author and non-author text never mix. If the endpoint errors, Scrapling reads the public status page
  (keyless; a logged-out page shows only some posts), except on the inline
  Telegram call, which never launches it and leaves the clip partial for the
  backfill. A thread that could not
  be read on a tweet with `replies > 0` is `needs_thread: true`,
  `enrichment_status: partial`, `last_error: thread_not_captured`, never `ok`
  (clips are captured in full, never silently partial); a tweet with `replies == 0` is not fetched. The author's own
  captured continuation clears the flag; a flag from the text heuristic (`1/5`,
  `🧵`) stays when no author continuation was found, and so does a Scrapling
  answer without one (a logged-out page proves nothing about what is missing).
- **Quoted posts** (`## Crawled content`) come with their whole thread and, for an
  X Article, its full text, from `/2/thread/<id>` of the quoted post. Posts quoted
  by the author's own thread count too. A quote inside the quote is read one level
  further (`QUOTE_MAX_LEVELS` 2: 95 % of 125 measured clips end there), at most
  `QUOTE_MAX_REQUESTS` (6) requests, 96 KB a quoted post and 192 KB together (the
  longest of 66 measured articles has 85 KB, half have under 15). Where it stops, a
  line in the clip names the next post; a thread that could not be read is named the same way.
- **Comments** come from the keyless `/2/conversation/<id>` (one request, first page,
  up to about 50). `## Author's comments` holds the author's answers, each below the
  comment it answers; `## Best comments` the `COMMENTS_MAX_OTHERS` (15) most liked of
  the others. A last line says how many of all comments stand in the clip, or why they
  could not be read; that never fails the clip. Clips that exist are not changed.
- **No video/STT/keyframes** — same as playwright path.
- **Rate-limit is 1s per call** — fxtwitter is forgiving but be polite.
  145 clips ≈ 2-3 minutes wall-clock.

### Backfilling `needs_thread` on already-enriched clips (`--reflag`)

`needs_thread` is written during enrichment, and the normal pass is idempotent
on `enriched_at` — so X clips enriched *before* the signal feature existed never
get evaluated. `--reflag` backfills exactly those:

```bash
node fxtwitter-enrich.mjs --vault ~/Documents/luna --reflag --dry-run   # inspect selection
node fxtwitter-enrich.mjs --vault ~/Documents/luna --reflag             # backfill
```

It selects already-enriched X clips lacking `needs_thread`, re-fetches the
tweet, runs the pure `detectThreadSignal`, and writes **only** `needs_thread:
true` (plus `enrichment_status: partial` and, when `last_error` is empty,
`last_error: thread_not_captured`) when it fires — no body change (body stays
byte-identical under the no-section G-3 guard). Idempotent: a clip already
flagged is skipped.

### Backfilling the thread onto every X clip (`x-thread-backfill.mjs`)

Clips enriched before the thread capture kept only post 1. The backfill re-fetches the
thread of **every** X clip under `Clippings/` at any depth (archived clips in
`_done/YYYY-MM/` too; `_media/` and `_synthesis/` are skipped), not only the `needs_thread: true` ones:

```bash
node x-thread-backfill.mjs --vault ~/Documents/luna                 # dry run: fetch + report, writes nothing
node x-thread-backfill.mjs --vault ~/Documents/luna --apply         # write
node x-thread-backfill.mjs --vault ~/Documents/luna --resume-after <last printed path, as printed>   # e.g. Clippings/_done/2026-05/x.md
```

Dry run is the default and writes nothing. Per clip it prints
`<path>\t<adds-text|no-new-text|fetch-failed>\t<chars the thread adds>`, then
`summary: seen=N adds-text=A no-new-text=B fetch-failed=C`. `--apply` rewrites
only the `## Thread` section and the fields it owns: `needs_thread` is dropped,
and `enrichment_status`/`last_error` only when they were just the
`thread_not_captured` stamp; `enriched_at` and the rest of the body are
untouched. A second `--apply` is a no-op (the identical section is detected).
One request per clip at 1 s: **about 25 minutes for 1383 clips** when the
endpoint answers; each clip the endpoint fails on (a deleted tweet) adds a
Scrapling attempt of up to 90 s, so an endpoint outage stretches the run to
hours. A failed fetch leaves the clip as it was and never aborts the run. A
thread already in the clip is only replaced by one that holds every post the
clip has (never shrunk), and only the author's own continuation clears a
`needs_thread` flag. `--limit` takes a positive integer. Exit 3 means a write
was reverted or a directory was unreadable (its clips were not seen). It does not run
triage, synthesis, digest or embedding: those are a separate, paid rerun.

### Pre-filtering a reread (`clip-reread-plan.mjs`)

Before a paid reread, code picks the X clips that matter. No LLM, no network;
dry run unless `--apply`:

```bash
node clip-reread-plan.mjs --vault ~/Documents/luna [--min-chars 280] [--kept-file kept.txt] [--apply]
```

Per clip: `<path>\t<kept|skipped|fresh>\t<reason>`. A triaged (`processed: true`) clip with
no `## Thread` is skipped `no-thread`; one whose thread adds no new URL and under
`--min-chars` new text is skipped `below-threshold`; otherwise it is kept for
`new-links`, `new-author-text` or `new-text`. A kept triaged clip is
**triage-skipped**: its triage fields stay, and `--apply` adds only the rule-derived
`thread_links` and `thread_handles` (frontmatter only, line endings kept, written
atomically). An untriaged clip is reported `fresh`: it gets its normal first triage,
unchanged, and is never in the synthesis batch. `_done/` and `_deferred.md` are not
planned, as synthesis never takes them. Pass `--kept-file` to get the kept list and
the one batched synthesis command over it (no command is printed without it). The run
ends with `summary: seen=N kept=K skipped=S fresh=F triage-skipped=T to-synthesise=K`. These counts are a plan: this tool runs no synthesis, and the printed command is paid and held by the ticket that owns the paid rerun. If a file or directory was unreadable the run exits 3, adds `unreadable=` / `unreadable-dirs=` to the summary and withholds the command.

### Re-flagging historical silent partials (`harvest-clip-body-batch.py --reflag-silent-partials`)

Clippings stamped ok over a partial capture before the full-capture audit stay ok until
marked. `python3 harvest-clip-body-batch.py <vault> --reflag-silent-partials
[--dry-run]` scans every note under `Clippings/` (including `_done/` and
`_evidence/`, excluding `_synthesis/` and `_deferred.md`) and writes
frontmatter-only marks, never the body:

- `harvest_skill: clip-body` + `harvest_status: ok` + a placeholder/template
  body → `harvest_status: partial` + `harvest_flag: thin-body`.
- `harvest_status: ok` + a `_Transcript unavailable` section → `harvest_status:
  partial` + `harvest_flag: transcript-unavailable`. The next run fetches the video
  again through the YouTube helper (the note keeps `harvested_at`); a transcript
  replaces the section and the flag, a miss is a deferred partial counted toward
  the same bound of 5.
- `enrichment_status: ok` + `needs_thread: true` → `enrichment_status: partial`
  + `last_error: thread_not_captured`.

Idempotent; the summary line counts notes once and breaks the count down by
reason. Run `--dry-run` first, and on a copy of the vault when unsure.

### Backfilling quote-tweet own-text (`--reenrich-quote-only`)

Clips enriched *before* the quote-tweet chooser fix whose tweet carried a quote recorded only
the quoted author's words; the `enriched_at` idempotence gate then skips them
forever. `--reenrich-quote-only` re-processes exactly those — `enrichment_source:
fxtwitter` + `tweet_has_quote: true` + **no** `## The Idea` + a **thin** body
(`isThinTweetBody`) — and skips every other clip. The thinness test is
load-bearing; the comment on `isQuoteOnlyClip` in `fxtwitter-enrich.mjs` says why.

```bash
node fxtwitter-enrich.mjs --vault ~/Documents/luna --reenrich-quote-only --dry-run   # inspect selection
node fxtwitter-enrich.mjs --vault ~/Documents/luna --reenrich-quote-only             # backfill
```

It re-fetches, adds `## The Idea` (through the normal body-fill + injection
re-screen path) and **replaces** the stale quote-context `## Crawled content`
section rather than adding a second one, so the article/media-shaped quotes that
rendered as a bare `t.co` line come back as real content. `enriched_at` is
bumped to the re-enrich date, never erased. Idempotent for every clip it exists
to repair: once one has `## The Idea` it is no longer a target. A quote-RT
whose author added no text of their own has nothing to body-fill, so instead
it gets a terminal `last_error: quote_only_no_own_text` marker (else it stays eligible on every run);
`enrichment_status` stays `ok` — the enrichment is complete, there's just no
`## The Idea` to add — and `isQuoteOnlyClip` treats a clip carrying that
marker as no longer eligible, so a later invocation of the switch skips it
rather than re-fetching and rewriting it. Mutually exclusive with `--reflag`.

### Backfilling X Articles (`x-media-fetch.py --backfill-articles`)

Covers `tweet_is_article: true` clips in the active, `_evidence/` and `_done/`
pools. It is a dry run unless `--apply` is given:

```bash
python x-media-fetch.py ~/Documents/luna --backfill-articles                     # inventory, no network
python x-media-fetch.py ~/Documents/luna --backfill-articles --apply             # 10 clips per step
python x-media-fetch.py ~/Documents/luna --backfill-articles --apply --limit 0   # everything
```

`--apply` runs three steps, each capped by `--limit` (step 1 counts only the
clips it rewrites):

1. `fxtwitter-enrich.mjs --recover-articles --apply` swaps a pre-fix article
   section for one that keeps links and embeds. The old section is found by
   re-rendering it the old way; a section that differs (hand edit, or the article
   changed upstream) is left alone. It, a deleted post and an answer with no
   article get an `article_recovery:` field and are not fetched again; delete the
   field to retry. The step stops after 5 fetch failures in a row.
2. `no-video` stamps are probed again. A clip that still has no media gets
   `media_probe_rev: 2` and is not probed again.
3. Clips with media are downloaded and enriched. An article keeps up to 60
   slides (20 for other clips). Already enriched clips are never re-downloaded.

A full run takes hours (10 s between clips): set `X_MEDIA_BUDGET_S=0`, or the
default 420 s budget stops the media step early. Re-running is safe.

### When fxtwitter is NOT the right tool

- You need reply threads with conversation context, or the payload the author
  parked in their own first reply ("repo in comment"). fxtwitter flags these
  `needs_thread: true`; no tool captures them since the cookie paths were removed.
- You hit a tweet that 404s on fxtwitter but renders in a logged-in
  browser (rare; usually a sus-flagged or age-gated tweet).

## Instagram embed enricher (no-login path)

No auth, no browser. Just bun + a network connection.

```bash
cd marketplace/plugins/obsidian-triage/tools
bun install   # one-time
bun ig-embed-enrich.mjs --vault ~/Documents/luna --limit 5 --dry-run
# Inspect output. When happy, drop --dry-run:
bun ig-embed-enrich.mjs --vault ~/Documents/luna
```

### What gets touched

For each Instagram clip with no `enriched_at:`, the script:

1. Matches `source:` against `instagram.com/(p|reel|reels|tv)/<shortcode>`;
   normalises `reels` → `reel` in the embed URL.
2. Fetches `https://www.instagram.com/<kind>/<shortcode>/embed/captioned/`
   with a plain `Mozilla/5.0` User-Agent (shared Instagram throttle, see Caveats).
3. Parses author (`CaptionUsername`), caption (`Caption` div), and
   optional poster image URL (`EmbeddedMediaImage`).
4. Adds frontmatter:
   ```yaml
   enriched_at: 2026-06-12
   enrichment_source: ig-embed
   enrichment_status: ok | failed
   ig_author: <username>           # only on success
   last_error: <code>              # only on failure
   ```
5. Inserts a `## Crawled content` body section (before `## Source`,
   else before `## Comments`, else appended) containing the author,
   caption text, and poster image URL (if found).

### Failure cases

| `last_error` value  | Meaning                                          |
|---------------------|--------------------------------------------------|
| `embed_no_caption`  | Login-walled, removed, or private post           |
| `http_<N>`          | HTTP error (e.g. `http_404`, `http_429`)         |
| `fetch_error`       | Network/timeout error                            |

Failed clips have **no** `enriched_at:` marker, so they are re-attempted on
the next run. Once available, the planned authenticated rung
(`playwright-crawl-ig.mjs`) handles login-walled posts.

G-3 invariant + YAML parse-validate + revert-on-failure all match the
fxtwitter enricher contract. Re-runs skip clips with `enriched_at:`.

### Known limitations

- **No-login only.** Private accounts, login-walled posts, and removed
  posts return `enrichment_status: failed`. Run the planned Playwright
  rung (not yet shipped) for those clips.
- **Caption parsing is regex-based.** Instagram's embed HTML is not versioned;
  if the `Caption` / `CaptionUsername` class names change, the extractor
  will start returning `embed_no_caption` on all posts. Check those class
  names if the enricher starts mass-failing.
- **Every Instagram request is throttled (Instagram warns on automated behaviour).** `ig-embed-enrich.mjs`,
  `ig-media-fetch.py` and the `instagram-*` health probes share one budget in
  `~/.himmel/state/instagram-throttle.json` (`lib/ig_throttle.py` / `lib/ig-throttle.mjs`):
  `HIMMEL_IG_MIN_GAP_S` (45) + `HIMMEL_IG_JITTER_S` (30) between requests,
  `HIMMEL_IG_DAILY_CAP` (30/UTC day), exponential backoff
  (`HIMMEL_IG_BACKOFF_BASE_S`, 60) after a failure, and a cooldown to UTC
  midnight after a 429 or checkpoint/challenge. A denied run stops with `HOLD`
  and leaves clips unmarked; the next day resumes. The health probe is cached
  (24 h ok / 1 h otherwise, `HIMMEL_IG_PROBE_CACHE`) and reports `cooldown`,
  not red, while the throttle holds. 100 clips no longer run in one burst.
- **Poster URL is a CDN URL with short expiry.** It works as a link at
  write-time but may 403 days later (CDN token expires). The clip body
  records it as a plain link, not an embedded image, intentionally.

## Setup (one-time)

```bash
cd marketplace/plugins/obsidian-triage/tools
bun install
```

`package.json` still lists `playwright@1.66.1`, but no script here imports it; page fetches go through Scrapling (`yt-scrapling-meta.py`) and yt-dlp. Bun runtime preferred; `node` (>=20) also works.

`node_modules/` is gitignored ("source files only ship in git"), so a
git-derived copy of this directory (notably the Claude plugin cache
install) never has it done automatically — `ensure-deps.sh` is the
preflight runbooks call instead of assuming this one-time step already
happened: fast no-op if deps are present, installs them
(without playwright's browser binaries) if not, non-zero + a remediation
message if it can't.

## Crawl (calibrate, then batch)

Dry-run first (no writes; prints what would be crawled):

```bash
bun playwright-crawl-youtube.mjs --vault ~/Documents/luna --limit 5 --dry-run
```

When the output looks right, drop `--dry-run`:

```bash
bun playwright-crawl-youtube.mjs --vault ~/Documents/luna
```

### What gets touched

For each matching clip (filter: `harvest_skill: clip-body` + matching source
host + no `crawled_at:`), the crawler appends ONE new `## Crawled content`
section to the body BEFORE `## Source` (or `## Comments`), and adds four
frontmatter markers:

```yaml
crawled_at: <ISO timestamp>
crawl_skill: scrapling-youtube
crawl_status: ok | partial | failed
last_error: <short>   # only on partial/failed
```

Body changes are constrained by the G-3 single-section-add invariant —
every existing section (`## The Idea`, `## Why I Saved This`, etc.) is
byte-identical post-crawl. Frontmatter parse-validates as YAML via
`js-yaml`; the crawler reverts to the pre-write baseline on any failure.

Re-runs are idempotent. Clips with `crawled_at:` already set are skipped.

### Rate limiting

Per-clip 3-5s jittered sleep BEFORE each network call. Sequential, one
Scrapling + yt-dlp run per clip, no Playwright. No retry on transcript-unavailable
— marked partial/failed + move on. (Operator can re-run on failed clips
selectively by manually clearing the `crawled_at:` marker.)

## Known limitations

- **YouTube transcript unavailable** on some videos (no auto-CC, age-gated,
  paid content, music-only). Marked `crawl_status: partial`,
  `last_error: transcript_unavailable`. Metadata and description are still captured.
- **Transcript-only crawl.** This crawler never downloads video, runs STT or
  extracts keyframes. Video analysis is the separate `/watch-youtube` path
  (`yt-watch.py`, with `--visual` for frames). With `--slug`, `--evidence-dir` and
  `--note` it writes `_evidence/<slug>.transcript.md` (source, coverage and method
  stamps) before anything summarises it, then injects `### Transcript` and one
  `### Visual Digest`. The IG and X media fetchers write the same artifact and take
  `--visual-digest`. Vision runs on local Ollama first, then Claude as the egress
  matrix allows for `luna-clippings`. The Codex fallback is refused because its
  reads cannot be confined to the frame directory; Gemini and OpenRouter are
  refused too. Whisper and the vision model share one flock,
  `~/.cache/luna/gpu.lock`.
- **No proxy / sleep-jitter randomization beyond 3-5s.** Aggressive bursts
  may trip rate limits. Run overnight, not synchronously.

## Future work

- **Authenticated Instagram rung.** `playwright-crawl-ig.mjs` is not
  implemented; login-walled Instagram clips stay `enrichment_status: failed`.

## Dedup sweep

URL-canonical + content-hash dedup detection. Mutates frontmatter only;
body is byte-identical post-write (G-3 invariant + revert-on-failure).

```bash
cd marketplace/plugins/obsidian-triage/tools
bun install   # picks up js-yaml + playwright (one-time)
bun dedup-sweep.mjs --vault ~/Documents/luna --dry-run
# Inspect the cluster report it would write. When happy:
bun dedup-sweep.mjs --vault ~/Documents/luna
```

CLI:

```
bun dedup-sweep.mjs --vault <path> [--phase url|content|all] [--dry-run] [--report-only]
```

### What gets touched

For each cluster of ≥2 clips sharing a canonical URL OR content hash:

- **canonical** clip (oldest by `date_clipped:`, tie-break lex path):
  ```yaml
  re_clipped_by:
    - "[[Clippings/dupe-1]]"
    - "[[Clippings/dupe-2]]"
  ```
- **each dupe** (URL):
  ```yaml
  harvest_dedup_target: "[[Clippings/<canonical>]]"
  harvest_status: dedup
  dedup_detected_at: 2026-05-27
  ```
- **each dupe** (content-hash):
  ```yaml
  content_dedup_target: "[[Clippings/<canonical>]]"
  harvest_status: content_dedup
  dedup_detected_at: 2026-05-27
  ```

### Preserve-on-existing

If a dupe already has `harvest_status: dedup` (or `content_dedup`) with
a `harvest_dedup_target:` set, the sweep **preserves** it — the operator
may have pointed it at a `30-Resources/Tech/` synthesis note (a wave-2
pattern) which is higher-fidelity than clip→clip. The canonical's
`re_clipped_by:` is still backfilled — the reverse-index records the
relationship either way.

### Detection methods

- **URL-canonical**: groups by `canonicalize(harvest_url_canonical || source)`
  using `lib/url-canonical.mjs`. Per-domain rules match the existing
  harvest tooling (x.com / youtube / github / medium / generic).
- **Content-hash**: only over `processed: true` clips NOT already in a
  URL-cluster. Normalises (lowercase, strip whitespace + image-only
  lines + empty wikilinks + scaffold H2 headers + template-italic
  placeholders) then SHA256. Clips whose normalised body is shorter
  than `DEDUP_MIN_CONTENT_BYTES` (default 200) are skipped — too short
  to differentiate, would produce spurious clusters of empty
  scaffold-only clips.

### Cluster report

`<vault>/60-Maps/dedup-clusters-<DATE>.md` lists every cluster with
canonical wikilink + dupe wikilinks + counts summary. Generated when
`--phase all` (default) or `--report-only`. Operator review surface.

## Component scan

Deep repo component inventory for `luna-ingest --deep`. gh-API only (no clone)
— bounded read surface. Scans skills / commands / agents / tools / plugin
manifests out of a repo and writes a cross-repo-deduped `30-Resources/Components/`
library plus feeds the Tech-note `## Reusable components` section.

```bash
cd marketplace/plugins/obsidian-triage/tools
bun install
bun component-scan.mjs --repo owner/repo --vault ~/Documents/luna --dry-run --emit json
# Inspect the JSON inventory. When happy, drop --dry-run to write the library:
bun component-scan.mjs --repo owner/repo --vault ~/Documents/luna
```

Flags, exit codes and the note-merge rules (append to `seen_in:` and `## Seen in`,
revert on a YAML failure, vault containment) are in the header of
`component-scan.mjs`.

## Follow-list scorer

Evidence-first scoring pipeline for the X/Twitter follow list
(`<vault>/30-Resources/ai-x-follow-list.md`). Three stages — two pure-code,
one a manual Claude judge pass in between — so the only non-deterministic
step in the whole pipeline is bounded to scoring, never to
evidence-gathering or tiering math.

### Stage 1 — `gather` (pure code)

For each roster handle (resolved from the current `ai-x-follow-list.md`
plus X clips in the vault, `lib/follow-roster.mjs`), fetches/derives
evidence and writes one dossier JSON to
`<vault>/30-Resources/.follow-scores/<handle>.json`: corpus evidence from
vault clips, an account fetch (see "Account-level fetch" below), extracted
+ verified claims (bio/tweet assertions checked against GitHub repos,
course URLs, etc.), and an injection screen (see "Injection screen"
below). A handle with an existing (fresh) dossier on disk is skipped
unless `--refetch`.

```bash
cd marketplace/plugins/obsidian-triage/tools
bun install   # one-time
bun follow-list-score.mjs gather --vault ~/Documents/luna --dry-run
# Inspect the roster it would gather. When happy, drop --dry-run:
bun follow-list-score.mjs gather --vault ~/Documents/luna
# Force a re-fetch of handles that already have a dossier:
bun follow-list-score.mjs gather --vault ~/Documents/luna --refetch
```

### Stage 2 — judge pass (manual, NEVER headless)

```bash
bun follow-list-score.mjs judge-prep --vault ~/Documents/luna
```

`judge-prep` trims every dossier via `trimForJudge` (redacts
injection-suspect accounts, caps sample tweets to 5) and writes the queue
to `<vault>/30-Resources/.follow-scores/_judge-queue.jsonl` — one
`{handle, charter_ref, trimmed_dossier}` line per handle. `charter_ref`
pins the judge charter's path + sha256 so a scoring run is reproducible
against the exact charter text it used.

A judge — an **interactive Claude session, or a dispatched subagent, never
a headless invocation** (no `-p`/`--print`/`--bg` flag) — reads
`follow-judge-charter.md`
(five 0-5 dimensions: `factual_reliability`, `resources`, `reach`,
`focus_fit`, `substance`; the crypto-neutrality rule that scores
crypto-tagged content on exactly the same axes as anything else; the
grounding rule that weights `verified` claims over `unverified`/
`contradicted` ones) against each queued dossier, and writes
`<vault>/30-Resources/.follow-scores/<handle>.judgment.json` per handle in
the exact output schema the charter specifies (`handle`, `scores`,
`confidence`, `rationale`, `grounding_notes` — no `tier`; tier is derived
deterministically in Stage 3, never assigned by the judge).

### Stage 3 — `assemble` (pure code)

```bash
bun follow-list-score.mjs assemble --vault ~/Documents/luna
```

Reads every `<handle>.judgment.json`, computes `composite` (weighted blend
of the five dimensions) → `adjusted` (scaled by confidence: high=1.0,
med=0.85, low=0.70) → `tier` (1/2/3/`exclude` via fixed thresholds —
`lib/follow-score.mjs` is the single source of truth for this math),
applies `follow-overrides.json` (below), and writes:

- `<vault>/30-Resources/ai-x-follow-list.md` — regenerates ONLY the
  `## Tier N` / `## Excluded` sections; frontmatter and any footer (e.g.
  an operator "why this list exists" blockquote) stay byte-identical.
- `<vault>/30-Resources/ai-x-follow-scores.md` — a full scorecard:
  subscores, confidence, composite/adjusted, verified-vs-other evidence
  counts, and a `low_sample: true` flag when the dossier's
  `roster.clip_count` is 0.

### Account-level fetch (`follow-account-source.json`)

`follow-account-source.json` encodes the Task 0 spike decision
(`spike_result: "A"`) — the account-level fetch source is the fxtwitter
user endpoint (`https://api.fxtwitter.com/<handle>`, fields
`followers`/`description`/`joined`), read at runtime by `gather`. If
`spike_result` were ever `"B"` (no confirmed account-level source),
`fetchAccount` degrades to a corpus-only shape (`followers`/`following`/
`bio`/`created_at` all `null`) and the `reach` judge dimension would have
to be scored from corpus evidence (tweet cadence, sample-tweet content)
alone rather than actual follower counts. This is a **spike-gated**
caveat: reach-scoring quality tracks whichever account source is
currently wired, not a fixed guarantee.

### Overrides (`follow-overrides.json`)

```json
{
  "whitelist": ["cyrilxbt"],
  "exclude": []
}
```

Applied in `assemble` after tiering: `exclude` force-removes a handle
regardless of computed score; `whitelist` guarantees presence — if the
computed tier is `exclude`, the handle is placed at Tier 3 (lowest
visible tier, never promoted higher) with an override note recorded in
both output files. Edit this file directly; there is no CLI flag for it.

### Injection screen

`gather` screens every untrusted text field a dossier carries
(`account.bio`, `repos.sample_descriptions[]`,
`corpus.sample_tweets[].text`) via the same
`harvest-clip-body-batch.py --scan-only` screener the fxtwitter enricher
uses, setting `dossier.injection_suspect`. **Fail-closed**: if the
scanner can't run at all, the dossier is flagged suspect rather than
trusted (`screen_status: screen_error`). `judge-prep`'s `trimForJudge`
never lets an injection-suspect account's raw bio/repo descriptions reach
the judge prompt — they're replaced with `[withheld: injection-suspect]`
— regardless of what the judge charter says; the redaction happens before
the charter is ever consulted.

### Hermetic test fixtures

`gather`'s external dependencies (`gh`, the fxtwitter account fetch, the
injection screener) are swappable via env vars for hermetic testing —
mirrors `fxtwitter-enrich.mjs`'s `FXT_FIXTURE` pattern: `FOLLOW_GH_FIXTURE`,
`FOLLOW_ACCOUNT_FIXTURE`, `FOLLOW_SCAN_FIXTURE` (each a file path or
inline JSON, keyed by call args / fetch URL). Unset in normal operator
use — real `gh`/fetch/screener run.

## Tests

Smoke tests live one level up:

```bash
bash ../tests/test-playwright-crawl.sh
bash ../tests/test-dedup-sweep.sh
bash ../tests/test-component-scan.sh
for t in ../tests/test-follow-*.sh; do bash "$t" || exit 1; done
```

Verifies: scripts pass `node --check`, package.json declares the right
deps, the crawler carries no cookie or storage-state path, and it exits rc=2 with a
clear message when the Scrapling venv is missing.

The dedup-sweep tests build a 4-clip fixture vault and verify the URL +
content cluster detection, idempotency, --dry-run / --report-only modes,
and the G-3 body-identity invariant.

`test-component-scan.sh` verifies the lib (classifyPath / extractComponent /
componentKey / selectComponentPaths), the `Components/` upsert (create,
cross-repo seen_in dedup, idempotent re-runs, cross-repo risk escalation, and
revert-on-malformed-frontmatter), and the realpath-under-vault path-safety
invariant.

The `test-follow-*.sh` suite covers the follow-list scorer
end-to-end: `test-follow-roster.sh` (handle normalization + roster
resolution), `test-follow-dossier.sh` (dossier schema + corpus evidence
build), `test-follow-verify.sh` (claim extraction + gh-api resource
verification), `test-follow-screen.sh` (injection screen + judge-view
redaction), `test-follow-list-score-gather.sh` (the `gather` CLI, hermetic
via `FOLLOW_GH_FIXTURE`/`FOLLOW_ACCOUNT_FIXTURE`/`FOLLOW_SCAN_FIXTURE`),
`test-follow-judge-prep.sh` (the `judge-prep` queue + charter pinning),
`test-follow-score.sh` (composite/adjusted/tier math + overrides +
render determinism), and `test-follow-list-score-assemble.sh` (the
`assemble` CLI end-to-end).
