# Decision 3123: the menu of the docs site has six groups

## Context

The menu of the docs site had five groups. Help for a new user stood in the fourth one, the guardrails were spread over three, and the notes vault was a group inside a group. The pages on the first steps, updating, taking himmel out and every guardrail are new or rewritten, and T3 Code is the way in.

## Decision

- The menu has six groups, in this order: Start, Guardrails, Many agents in T3 Code, Second brain, Look things up, For contributors. The operator approved it on 2027-01-01.
- "Start" holds what a new user needs, from the first page to taking himmel out, and help when something is wrong. The install page stays there because the first step sends the reader to it.
- Each page of the former menu stays in the menu, once.
- The menu names only pages that exist. A new page brings its own entry.
- This replaces the menu of decision 132.
- On 2027-01-02 the operator took out three entries: "What himmel is" and "Jarvis subsystems", whose pages are gone, and "Telegram bridge", whose page stays at its address and comes back to the menu when the bridge is ready.
- On 2027-01-02 two entries came in: "Settings", a short page under Start, and "Profiles for a session" under Look things up.

## Consequences

- `site/astro.config.mjs` holds the menu, and `scripts/docs-site/sidebar-v5-frame1.txt` holds the same menu for the comparison in `scripts/docs-site/test-site-build.sh`. A change to the menu changes both.
- No page moves: every address stays as it was. The addresses of the two pages that are gone lead to the start page and to The chief and its workers.
