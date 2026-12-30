# UI design quality checks

A UI change is not done until you have looked at it. Run the page, take a screenshot at
desktop and at a narrow phone width, and check each of these:

1. Layout: nothing overlaps, overflows or clips; alignment follows one grid; content
   has a sensible reading order.
2. Hierarchy: one clear primary element per view; headings, body and captions are
   distinct in size and weight; the main action is the most prominent control.
3. Spacing: a consistent scale (for example multiples of 4 or 8 px); related items sit
   closer than unrelated ones; no cramped or empty gaps.
4. Contrast and accessibility: body text at least 4.5:1 against its background, large
   text and icons at least 3:1; every control reachable and visible by keyboard with a
   focus ring; images have alt text; tap targets at least 44 px.
5. Responsive states: test the narrow width, the wide width, long text, an empty state, a
   loading state, an error state and the hover, focus and disabled states of each control.
6. Motion: respect `prefers-reduced-motion`; nothing essential depends on an animation.
7. Fidelity: the result matches the reference or brief; fonts, colors and radii come from
   the project's tokens, not one-off values.

Report the screenshot paths and which of the seven checks you ran. If you could not
render the page, say so instead of claiming it looks right.
