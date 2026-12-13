# Visual digest demo

## 1. Silent smooth-motion demo (20 s, no cuts)

- Before: scene threshold 0.35 gave **0** frame(s); no digest.
- After: uniform sampler gave **4** frames, 4 images sent; `local-ollama:gemma4:26b` took **13.1 s**, peak VRAM 23578 MiB (base 4079).
- Note state: ['enrichment_state: enriched', 'pending_stages: []']

```text
### Visual Digest <!-- visual-digest 2026-12-12 via local-ollama:gemma4:26b --> **Visual Thesis:** The clip presents a continuous digital zoom into the complex boundary of a Mandelbrot set fractal. It demonstrates the self-similar, infinite complexity of the mathematical structure through increasingly deep levels of magnification. **UI/CV Mechanism & Motion:** The sequence functions as a mathematical zoom animation. Starting from a wide view of the main cardioid and primary bulb (Frame 1), the camera moves deeper into the "seahorse valley" or similar filamentary regions. The motion is a non-linear progression where each subsequent frame (2, 3, and 4) represents a higher magnification level, transitioning from large-scale geometric shapes to intricate, repeating micro-structures that mimic the original form. **Verbatim Code/Diagram Text:** none
```

## 2. IG carousel (4 slides + 1 reel with speech), through ig-media-fetch.py enrich_batch

- before: 7.2 s; Visual Digest=False, Transcript=True, slides-pending-digest marker=True, transcript artifact=True, peak VRAM 23499 MiB; state ['enrichment_state: text_ready', 'pending_stages: [transcript, visual_digest]']
- after: 16.9 s; Visual Digest=True, Transcript=True, slides-pending-digest marker=True, transcript artifact=True, peak VRAM 23935 MiB; state ['enrichment_state: enriched', 'pending_stages: []']

Transcript artifact stamps:

```text
type: transcript
processed: true
slug: demo-ig-carousel
source: "https://www.instagram.com/p/DEMOcarousel1/"
coverage: "full"
method: "faster-whisper:default"
created: 2026-12-12T00:47:09Z
```

Transcript excerpt:

```text
### Transcript **Slide 5 (video):** מי מזהה את הסרט, מי מכיר את הסרט חמישים דייטים ראשונים, אוקיי? סרט דבילי לחלוטין מלפני נראה לי איזה עשרים וחמש שנה, משהו כזה. למי ש... לשלושה צעירים שלא מכירים את חמישים דייטים ראשונים, הסרט מדבר על בחורה בשם לוסי שנפגעת בתאונת דרכים ויש לה פגיעה מוחית שפוגעת לה ב ...
```

Digest:

```text
### Visual Digest <!-- visual-digest 2026-12-12 via local-ollama:gemma4:26b --> **Visual Thesis:** The clip presents a collection of four distinct technical snippets—Python code, a Docker command, a system architecture diagram, and a SQL query—arranged as a contact sheet of common software engineering tasks. **UI/CV Mechanism & Motion:** The video functions as a static montage of four numbered tiles (1 through 4) that are subsequently expanded into full-size detail frames. There is no motion within the frames; the transition is a simple jump-cut from the grid layout to individual close-ups of each code block. **Verbatim Code/Diagram Text:** ```python def fetch(url, retries=3): for n in range(retries): r = http.get(url) if r.ok: return r.json() raise Timeout(url) ``` ```sql SELECT user_id, COUNT(*) FROM events WHERE ts > now() - '7 days' GROUP BY 1; ``` ```bash $ docker run --gpus all \ - ...
```

## 3. YouTube talk (telegram-3728, Hebrew, 33 min), through yt-watch.py

- Before: helper transcript segments=0, error=`yt_dlp_error`.
- After: transcript via `yt-dlp-captions-orig`, artifact=True, frames=4, Visual Digest=True, Transcript block=True; 72.8 s total incl. 720p download, peak VRAM 23385 MiB.
- Vision call: `local-ollama:gemma4:26b` 14.4 s; error=None

Artifact stamps:

```text
type: transcript
processed: true
slug: telegram-3728-youtube-from-youtube-com-watch
source: "https://www.youtube.com/watch?v=40nk5ZWOueE"
coverage: "full"
method: "yt-dlp-captions-orig"
created: 2026-12-12T00:47:38Z
```

Transcript excerpt:

```text
### Transcript היי, מה נשמע? כיף להיות פה, פעם ראשונה שאני חושבת שאני באמת בקהילה שלכם. [מחיאות כפיים] ההרצאה הזאת נקראת 50 דייטים ראשונים עם קלוד. אנחנו הולכים לצلول מאוד מאוד עמוק היום, אז שיהיה לנו בהצלחה. קודם כל בהרמת יד, מי מזהה את הסרט, מי מכיר את הסרט 50 דייטים ראשונים? אוקיי. סרט דבילי לחלו ...
```

Digest:

```text
### Visual Digest <!-- visual-digest 2026-12-12 via local-ollama:gemma4:26b --> **Visual Thesis:** The clip shows a presentation by Ariel Shulman from NVIDIA titled "The Agentic Shift," which explores the fundamental mechanics of Large Language Models, including tokenization, decoding processes, and the relationship between context length and communication quality. **UI/CV Mechanism & Motion:** The video transitions through three distinct presentation slides. The first slide defines "Tokens" as chunks of text with associated numerical embeddings. The second slide illustrates the "Decode" process, specifically "System 1" decoding, where a Transformer model selects from a closed set of options (tape, note, message, photo) to complete a sentence. The third slide displays a graph showing the relationship between "quality of communication" and "context length," depicting a curve that rises an ...
```

## RED controls

- Denied providers (google-gemini, openrouter, google-gemini-api): exit 3 (must be non-zero), digest written=False (must be False); output `{"slug": "demo-red", "deferred": true, "error": "no_provider: google-gemini:egress_denied; openrouter:egress_denied; google-gemini-api:egress_denied"}`
- Batch run, local Ollama unreachable, `claude` and `codex` shims on PATH: exit 3 (3 = deferred), fallback calls=[] (must be empty), digest written=False (must be False), body unchanged=True; state ['enrichment_state: text_ready', 'pending_stages: [visual_digest]', 'attempt_count: 1', 'next_retry_at: 2026-12-12T01:03:43Z']
- Two GPU jobs without the lock overlap: **True** (must be True)
- Two GPU jobs with the lock overlap: **False** (must be False)

## `_evidence/` scanners vs a `.transcript.md` artifact

Each tool runs on a scratch vault with the artifact and on the same vault without it. `same output` must be True; `state differs` compares what the tool wrote with the artifact left out, and must be False.

| tool | rc with / without | same output | state differs |
| --- | --- | --- | --- |
| harvest-clip-body-batch --dry-run | 0 / 0 | True | False |
| harvest-clip-body-batch --reflag-silent-partials --dry-run | 0 / 0 | True | False |
| harvest-clip-body-batch --rescan-flags --no-second-opinion | 0 / 0 | True | False |
| clip-funnel | 0 / 0 | True | False |
| synthesize-stubs (dry-run) | 0 / 0 | True | False |
| daily-timeline | 0 / 0 | True | False |
| apply-clip-actions (dry-run) | 0 / 0 | True | False |
| dedup-sweep --report-only | 0 / 0 | True | False |
| ig-media-fetch --dry-run --include-evidence | 0 / 0 | True | False |
| x-media-fetch --dry-run --include-evidence | 0 / 0 | True | False |
| is-thin-cli on the artifact | 0 / None | None | False |

is-thin-cli output on the artifact: `thin`
