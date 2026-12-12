# Visual digest demo

## 1. Silent smooth-motion demo (20 s, no cuts)

- Before: scene threshold 0.35 gave **0** frame(s); no digest.
- After: uniform sampler gave **4** frames, 4 images sent; `local-ollama:gemma4:26b` took **53.8 s**, peak VRAM 23287 MiB (base 5591).
- Note state: ['enrichment_state: enriched', 'pending_stages: []']

```
### Visual Digest <!-- visual-digest 2026-12-12 via local-ollama:gemma4:26b --> **Visual Thesis:** The clip presents a continuous digital zoom into the complex boundary of a Mandelbrot set fractal. It demonstrates the self-similar, infinite complexity of the mathematical structure through increasing levels of magnification. **UI/CV Mechanism & Motion:** The sequence functions as a mathematical zoom animation. Starting from a wide view of the main cardioid and primary bulb (Frame 1), the camera moves deeper into the "seahorse valley" region. The motion transitions from Frame 1 to Frame 4 by progressively centering on smaller, repeating sub-structures, where the colorful, swirling patterns of the escape-time algorithm become increasingly intricate and fine-grained. **Verbatim Code/Diagram Text:** none
```

## 2. IG carousel (4 slides + 1 reel with speech), through ig-media-fetch.py enrich_batch

- before: 7.2 s; Visual Digest=False, Transcript=True, slides-pending-digest marker=True, transcript artifact=True, peak VRAM 23254 MiB; state ['enrichment_state: text_ready', 'pending_stages: [transcript, visual_digest]']
- after: 27.8 s; Visual Digest=True, Transcript=True, slides-pending-digest marker=True, transcript artifact=True, peak VRAM 23953 MiB; state ['enrichment_state: enriched', 'pending_stages: []']

Transcript artifact stamps:

```
type: transcript
processed: true
slug: demo-ig-carousel
source: "https://www.instagram.com/p/DEMOcarousel1/"
coverage: "full"
method: "faster-whisper:default"
created: 2026-12-12T00:31:32Z
```

Transcript excerpt:

```
### Transcript **Slide 5 (video):** מי מזהה את הסרט, מי מכיר את הסרט חמישים דייטים ראשונים, אוקיי? סרט דבילי לחלוטין מלפני נראה לי איזה עשרים וחמש שנה, משהו כזה. למי ש... לשלושה צעירים שלא מכירים את חמישים דייטים ראשונים, הסרט מדבר על בחורה בשם לוסי שנפגעת בתאונת דרכים ויש לה פגיעה מוחית שפוגעת לה ב ...
```

Digest:

```
### Visual Digest <!-- visual-digest 2026-12-12 via anthropic:claude-sonnet --> **Visual Thesis:** The clip is a four-slide, dark-themed carousel of short monospace snippets from different technical areas: a Python retry helper, a Docker GPU command, a proxy and cache chain, and a SQL query. It argues nothing connected. It reads as a set of independent developer tips. **UI/CV Mechanism & Motion:** The clip is a static sequence with no animation, cursor or highlighting. Each frame is a full-screen slide with light monospace text at the top left on a dark navy background. Sheet 1 has four tiles and a blank black fifth cell, so nothing sits there. - Frame 1: Python code with nested indentation. - Frame 2: a shell command with backslash line continuations. - Frame 3: a one-line arrow diagram with a note beneath it. - Frame 4: SQL. Only the text changes between frames. I had full-size detail  ...
```

## 3. YouTube talk (telegram-3728, Hebrew, 33 min), through yt-watch.py

- Before: helper transcript segments=0, error=`yt_dlp_error`.
- After: transcript via `yt-dlp-captions-orig`, artifact=True, frames=4, Visual Digest=True, Transcript block=True; 79.3 s total incl. 720p download, peak VRAM 23945 MiB.
- Vision call: `local-ollama:gemma4:26b` 21.1 s; error=None

Artifact stamps:

```
type: transcript
processed: true
slug: telegram-3728-youtube-from-youtube-com-watch
source: "https://www.youtube.com/watch?v=40nk5ZWOueE"
coverage: "full"
method: "yt-dlp-captions-orig"
created: 2026-12-12T00:32:11Z
```

Transcript excerpt:

```
### Transcript היי, מה נשמע? כיף להיות פה, פעם ראשונה שאני חושבת שאני באמת בקהילה שלכם. [מחיאות כפיים] ההרצאה הזאת נקראת 50 דייטים ראשונים עם קלוד. אנחנו הולכים לצلول מאוד מאוד עמוק היום, אז שיהיה לנו בהצלחה. קודם כל בהרמת יד, מי מזהה את הסרט, מי מכיר את הסרט 50 דייטים ראשונים? אוקיי. סרט דבילי לחלו ...
```

Digest:

```
### Visual Digest <!-- visual-digest 2026-12-12 via local-ollama:gemma4:26b --> **Visual Thesis:** The clip shows a presentation by Ariel Shulman from NVIDIA titled "The Agentic Shift," which explores fundamental concepts of Large Language Models, including tokenization, decoding mechanisms, and the relationship between context length and communication quality. **UI/CV Mechanism & Motion:** The video transitions through three distinct presentation slides. The first slide defines "Tokens" and displays a list of text chunks paired with their numerical vector embeddings. The second slide illustrates the "Decode" process, specifically "System 1" decoding, showing a Transformer architecture diagram alongside a probability distribution for completing a sentence. The third slide presents a line graph showing the relationship between "quality of communication" and "context length," depicting a c ...
```

## RED controls

- Denied providers (google-gemini, openrouter, google-gemini-api): exit 1 (must be non-zero), note unchanged=True; output `{"slug": "demo-red", "error": "RuntimeError: no_provider: google-gemini:egress_denied; openrouter:egress_denied; google-gemini-api:egress_denied"}`
- Two GPU jobs without the lock overlap: **True** (must be True)
- Two GPU jobs with the lock overlap: **False** (must be False)
