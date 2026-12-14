# Seedance prompting guide

Applies to `seedance_2_0`, `seedance_2_0_mini`, and `seedance_2_5`.

## Core structure

Seedance is a multi-shot, narrative-arc video engine. State the shot container **upfront** before
describing the visuals:

```text
[<N> shots, <D> seconds total, <aspect> aspect ratio]
Shot 1 (0s-4s): [Subject & appearance] [Setting] [Concrete beat-by-beat action] [Camera move] [Lighting & style] [Audio/dialogue]
Shot 2 (4s-8s): [Transition or cut] [Action escalation] [Camera move] [Audio/SFX]
```

## Rules that matter

- **Declare shot count, total duration, and aspect ratio on line 1.** Without an upfront structure,
  the model drifts or blends cuts together.
- **Script a clear escalation arc** across shots (for example: calm establishing shot → tension or
  trigger → peak action / reveal) instead of repeating static adjectives.
- **Use beat-by-beat physical choreography** for action, transformations, and first-person POVs.
  Lock perspective explicitly (`first-person POV, camera mounted at eye level`) so the viewpoint
  does not break mid-clip.
- **Leverage multimodal references** (up to 9 simultaneous inputs: images, videos, and audio):
  - Image references lock character faces, outfits, or products.
  - Video references transfer camera pacing or motion choreography.
  - Audio references anchor voice timbre and rhythm for synchronized native audio.
- **Draft short before scaling up:** test composition and motion on a short duration or mini tier
  (`seedance_2_0_mini`) before rendering final long takes.

## Web playback caveat

`seedance_2_5` produces HEVC video, which Linux Chromium cannot decode directly. Transcode to
H.264 (`libx264 -pix_fmt yuv420p -movflags +faststart`) before embedding in web pages or slides.

Sources: Higgsfield AI Seedance 2.0 / 2.5 prompting guides (`https://higgsfield.ai/blog`).
