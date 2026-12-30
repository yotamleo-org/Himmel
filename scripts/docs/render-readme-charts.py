#!/usr/bin/env python3
"""render-readme-charts.py — render the README's overview SVG charts.

Generates four GitHub-safe, light+dark SVG diagrams matching docs/assets/flows.svg:
  - docs/assets/safety-layers.svg     (four layers of protection)
  - docs/assets/modular-tracks.svg    (Guarded Core + optional tracks)
  - docs/assets/measured-metrics.svg  (verified metrics with samples & CIs)
  - docs/assets/what-runs-where.svg   (adopted repo, ~/himmel engine, optional vault)

Plain CSS inside each SVG (no JavaScript), scoped class prefixes so files render
cleanly inside GitHub <img> tags and inlined pages alike.

Edit this script, never the SVGs; then re-render:

    python3 scripts/docs/render-readme-charts.py
    python3 scripts/docs/render-readme-charts.py --out-dir DIR

scripts/docs/test-readme-hygiene.sh and scripts/docs/test-render-readme-charts.sh
fail when any committed SVG differs from what this script renders. Stdlib only,
deterministic output.
"""

import argparse
import os

W = 960

BASE_CSS = """
.{cls} {{
  --hc-bg: #ffffff;
  --hc-panel: #f6f8fa;
  --hc-node: #ffffff;
  --hc-node-hi: #eff6ff;
  --hc-ink: #1f2328;
  --hc-muted: #59636e;
  --hc-line: #d0d7de;
  --hc-wire: #b6c2cf;
  --hc-accent: #0969da;
  --hc-accent-bg: #ddf4ff;
  --hc-ok: #1a7f37;
  --hc-ok-bg: #dafbe1;
  --hc-warn: #9a6700;
  --hc-warn-bg: #fff8c5;
  --hc-err: #cf222e;
  --hc-err-bg: #ffebe9;
  --hc-track: #eaeef2;
  font-family: ui-sans-serif, system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif;
}}
@media (prefers-color-scheme: dark) {{
  .{cls} {{
    --hc-bg: #0b1017;
    --hc-panel: #111822;
    --hc-node: #151d28;
    --hc-node-hi: #132338;
    --hc-ink: #eef2f7;
    --hc-muted: #8b98a9;
    --hc-line: #283445;
    --hc-wire: #3b4b61;
    --hc-accent: #58a6ff;
    --hc-accent-bg: #132a46;
    --hc-ok: #56d364;
    --hc-ok-bg: #122b1d;
    --hc-warn: #e3b341;
    --hc-warn-bg: #2b210e;
    --hc-err: #f85149;
    --hc-err-bg: #311518;
    --hc-track: #1f2937;
  }}
}}
.{cls} .mono {{ font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; }}
.{cls} .frame {{ fill: var(--hc-bg); stroke: var(--hc-line); stroke-width: 1; }}
.{cls} .bar {{ fill: var(--hc-panel); stroke: var(--hc-line); stroke-width: 1; }}
.{cls} .dot {{ fill: var(--hc-line); opacity: 0.42; }}
.{cls} .hdr {{ fill: var(--hc-ink); font-size: 14px; font-weight: 650; letter-spacing: -0.01em; }}
.{cls} .sub {{ fill: var(--hc-muted); font-size: 11px; }}
.{cls} .meta {{ fill: var(--hc-muted); font-size: 9.5px; }}
.{cls} .card {{ fill: var(--hc-node); stroke: var(--hc-line); stroke-width: 1.5; }}
.{cls} .card-hi {{ fill: var(--hc-node-hi); stroke: var(--hc-accent); stroke-width: 2; }}
.{cls} .card-ok {{ fill: var(--hc-node); stroke: var(--hc-ok); stroke-width: 1.75; }}
.{cls} .title {{ fill: var(--hc-ink); font-size: 13.5px; font-weight: 650; }}
.{cls} .body {{ fill: var(--hc-muted); font-size: 11px; }}
.{cls} .copy {{ fill: var(--hc-ink); font-size: 11px; }}
.{cls} .eyebrow {{ font-size: 9.5px; font-weight: 700; letter-spacing: 0.04em; }}
.{cls} .divider {{ stroke: var(--hc-line); stroke-width: 1; }}
.{cls} .wire {{ fill: none; stroke: var(--hc-wire); stroke-width: 2; stroke-linecap: round; stroke-linejoin: round; }}
.{cls} .wire-dash {{ fill: none; stroke: var(--hc-wire); stroke-width: 2; stroke-dasharray: 5 4; stroke-linecap: round; }}
.{cls} .chip-text {{ font-size: 10.5px; font-weight: 600; }}
.{cls} .num {{ font-size: 25px; font-weight: 700; letter-spacing: -0.02em; }}
.{cls} .track {{ fill: var(--hc-track); }}
.{cls} .ci {{ stroke: var(--hc-ink); stroke-width: 1.75; stroke-linecap: round; opacity: 0.85; }}
"""


def svg_shell(cls, height, title, desc, header_left, header_right, footer_left, footer_right, body, defs=""):
    dot_id = f"{cls}-dots"
    inner_h = height - 88
    footer_y = height - 44
    return (
        f'<svg class="{cls}" xmlns="http://www.w3.org/2000/svg" width="{W}" height="{height}" '
        f'viewBox="0 0 {W} {height}" role="img" aria-labelledby="{cls}-t {cls}-d">\n'
        f'<title id="{cls}-t">{title}</title>\n'
        f'<desc id="{cls}-d">{desc}</desc>\n'
        '<defs>\n'
        f'  <pattern id="{dot_id}" width="24" height="24" patternUnits="userSpaceOnUse">\n'
        '    <circle class="dot" cx="2" cy="2" r="1"/>\n'
        '  </pattern>\n'
        f'{defs}'
        '</defs>\n'
        f'<style>{BASE_CSS.format(cls=cls).strip()}</style>\n'
        f'<rect class="frame" x="0.5" y="0.5" width="{W - 1}" height="{height - 1}" rx="12"/>\n'
        f'<rect x="1" y="44" width="{W - 2}" height="{inner_h}" fill="url(#{dot_id})"/>\n'
        f'<path class="bar" d="M 12 0.5 H {W - 12} Q {W - 0.5} 0.5 {W - 0.5} 12 V 44 H 0.5 V 12 Q 0.5 0.5 12 0.5 Z"/>\n'
        f'<text class="hdr" x="20" y="27">{header_left}</text>\n'
        f'<text class="sub mono" x="{W - 20}" y="26" text-anchor="end">{header_right}</text>\n'
        f'{body}'
        f'<path class="bar" d="M 0.5 {footer_y} H {W - 0.5} V {height - 12} Q {W - 0.5} {height - 0.5} '
        f'{W - 12} {height - 0.5} H 12 Q 0.5 {height - 0.5} 0.5 {height - 12} Z"/>\n'
        f'<text class="sub" x="20" y="{footer_y + 26}">{footer_left}</text>\n'
        f'<text class="sub mono" x="{W - 20}" y="{footer_y + 26}" text-anchor="end">{footer_right}</text>\n'
        '</svg>\n'
    )


def render_safety_layers():
    height = 432
    layers = [
        (
            "1",
            "LAYER 1 · ON YOUR MACHINE",
            "Before a tool runs",
            ("Stops risky reads and edits on main; destructive commands",
             "with the optional himmel-guard plugin."),
            "BLOCKED AT THE TOOL CALL",
            "var(--hc-err)",
            "var(--hc-err-bg)",
            [("No .env / key leaks", 132), ("rm -rf / reset: himmel-guard", 164), ("No edits on main", 124)],
        ),
        (
            "2",
            "LAYER 2 · GIT &amp; CI",
            "Before code leaves your branch",
            "Local git hooks and your existing CI verify every commit and PR.",
            "CHECKED BEFORE SHIPPING",
            "var(--hc-accent)",
            "var(--hc-accent-bg)",
            [("Commit &amp; push checks", 138), ("Your existing CI", 124), ("No merge on red CI", 142)],
        ),
        (
            "3",
            "LAYER 3 · SECOND PAIR OF EYES",
            "Independent review before merge",
            "A fresh model audits the diff; every finding is answered against code.",
            "REQUIRED BEFORE MERGE",
            "var(--hc-warn)",
            "var(--hc-warn-bg)",
            [("GPT or Claude audit", 138), ("Every finding ruled", 136), ("Chief GO in fleets", 130)],
        ),
        (
            "4",
            "LAYER 4 · HUMAN ONLY",
            "Your call only",
            "Routine checks stay automatic so you focus on real decisions.",
            "RESERVED FOR YOU",
            "var(--hc-ok)",
            "var(--hc-ok-bg)",
            [("Specs &amp; product calls", 144), ("Branch conflicts", 130), ("Final releases", 130)],
        ),
    ]

    parts = []
    parts.append('<line class="wire" x1="46" y1="96" x2="46" y2="336"/>\n')

    for idx, (num, eyebrow, title, desc, chip_hdr, color, bg, chips) in enumerate(layers):
        cy = 96 + idx * 80
        card_y = cy - 34
        parts.append(
            f'<circle cx="46" cy="{cy}" r="16" fill="{bg}" stroke="{color}" stroke-width="1.75"/>\n'
            f'<text class="mono" x="46" y="{cy + 4.5}" text-anchor="middle" font-size="13" font-weight="700" fill="{color}">{num}</text>\n'
            f'<rect class="card" x="80" y="{card_y}" width="858" height="68" rx="10"/>\n'
            f'<rect x="80" y="{card_y + 10}" width="4" height="48" rx="2" fill="{color}"/>\n'
            f'<text class="eyebrow mono" x="98" y="{card_y + 19}" fill="{color}">{eyebrow}</text>\n'
            f'<text class="title" x="98" y="{card_y + 38}">{title}</text>\n'
            + ''.join(f'<text class="body" x="98" y="{card_y + y}">{line}</text>\n'
                      for y, line in (zip((52, 64), desc) if isinstance(desc, tuple) else [(56, desc)]))
            +
            f'<line class="divider" x1="484" y1="{card_y + 13}" x2="484" y2="{card_y + 55}"/>\n'
            f'<text class="eyebrow mono" x="502" y="{card_y + 21}" fill="var(--hc-muted)">{chip_hdr}</text>\n'
        )
        cx = 502
        for label, w in chips:
            parts.append(
                f'<rect x="{cx}" y="{card_y + 30}" width="{w}" height="26" rx="13" '
                f'fill="{bg}" stroke="{color}" stroke-width="1"/>\n'
                f'<text class="chip-text" x="{cx + w / 2:.1f}" y="{card_y + 46.5}" '
                f'text-anchor="middle" fill="{color}">{label}</text>\n'
            )
            cx += w + 8

    return svg_shell(
        cls="himmel-layers",
        height=height,
        title="himmel: four layers of protection",
        desc=(
            "Four safety layers in himmel: Layer 1 stops .env leaks and direct edits on main before a tool runs, "
            "and with the optional himmel-guard plugin destructive commands like rm -rf; Layer 2 runs local git hooks and gates merges "
            "on your existing CI; Layer 3 runs independent cross-model or Claude review and requires "
            "ruled findings and chief GO in fleet runs; Layer 4 leaves specs, conflicts, and releases to humans."
        ),
        header_left="Four layers of protection",
        header_right="Enforced by software · never forgotten in chat",
        footer_left="Mistakes stop at the lowest layer possible — before they reach your repo or your inbox.",
        footer_right="GitHub + Bitbucket Cloud",
        body="".join(parts),
    )


def render_modular_tracks():
    height = 392
    defs = (
        '  <marker id="hm-arr" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">\n'
        '    <path d="M 1 1.5 L 8.5 5 L 1 8.5 z" fill="var(--hc-wire)"/>\n'
        '  </marker>\n'
    )

    parts = []
    parts.append(
        '<path class="wire" d="M 300 196 H 330 V 145 H 356" marker-end="url(#hm-arr)"/>\n'
        '<path class="wire" d="M 330 196 V 271 H 356" marker-end="url(#hm-arr)"/>\n'
    )

    parts.append(
        '<rect class="card-hi" x="22" y="64" width="278" height="264" rx="11"/>\n'
        '<rect x="38" y="80" width="134" height="22" rx="11" fill="var(--hc-accent-bg)" stroke="var(--hc-accent)" stroke-width="1"/>\n'
        '<text class="eyebrow mono" x="105" y="94.5" text-anchor="middle" fill="var(--hc-accent)">START HERE · 2 MIN</text>\n'
        '<text x="38" y="128" font-size="16" font-weight="700" fill="var(--hc-ink)">Guarded Core</text>\n'
        '<text class="sub mono" x="38" y="146">--scope project</text>\n'
        '<line class="divider" x1="38" y1="158" x2="284" y2="158"/>\n'
    )

    core_items = [
        "Isolated branch &amp; folder per task",
        "Secret &amp; destructive-command guards",
        "Local commit &amp; push checks",
        "Local web UI (himmelctl ui)",
        "Clean, reversible uninstall",
    ]
    for i, item in enumerate(core_items):
        y = 180 + i * 22
        parts.append(
            f'<text class="mono" x="38" y="{y}" font-size="12" font-weight="700" fill="var(--hc-ok)">✓</text>\n'
            f'<text x="56" y="{y}" font-size="11.5" fill="var(--hc-ink)">{item}</text>\n'
        )

    parts.append(
        '<rect x="38" y="286" width="246" height="26" rx="7" fill="var(--hc-ok-bg)" stroke="var(--hc-ok)" stroke-width="1"/>\n'
        '<text class="chip-text" x="161" y="303" text-anchor="middle" fill="var(--hc-ok)">Complete on its own</text>\n'
    )

    parts.append(
        '<text class="eyebrow mono" x="362" y="76" fill="var(--hc-muted)">OPTIONAL TRACKS · ADD LATER, TURN OFF ANYTIME</text>\n'
    )

    tracks = [
        (
            362,
            88,
            "OPTIONAL · --with-codex",
            174,
            "var(--hc-accent)",
            "var(--hc-accent-bg)",
            "Independent Review",
            "Second-model PR review (GPT via Codex)",
            "or Claude alone, plus critic scorecards.",
            "/pr-check · /cr-scores · /cr-tune",
        ),
        (
            656,
            88,
            "OPT-IN · SHIFTS",
            116,
            "var(--hc-warn)",
            "var(--hc-warn-bg)",
            "Shifts &amp; Spend Guard",
            "Usage-window check before heavy runs,",
            "unattended queues, and one summary.",
            "usage-preflight.sh · /afk-shift",
        ),
        (
            362,
            214,
            "OPT-IN · MULTI-AGENT",
            154,
            "var(--hc-ok)",
            "var(--hc-ok-bg)",
            "Parallel Fleet",
            "One chief coordinates parallel workers",
            "with commit-pinned GO &amp; live Fleet UI.",
            "chief · workers · himmelctl ui",
        ),
        (
            656,
            214,
            "OPTIONAL · luna install profile",
            222,
            "var(--hc-muted)",
            "var(--hc-panel)",
            "Second Brain &amp; Mobile",
            "Cross-project Obsidian vault, local",
            "search, code maps, and Telegram alerts.",
            "qmd · graphify · Telegram bridge",
        ),
    ]

    for x, y, badge, bw, color, bg, title, line1, line2, footer in tracks:
        parts.append(
            f'<rect class="card" x="{x}" y="{y}" width="282" height="114" rx="10" stroke-dasharray="5 3"/>\n'
            f'<rect x="{x + 14}" y="{y + 12}" width="{bw}" height="20" rx="10" fill="{bg}" stroke="{color}" stroke-width="1"/>\n'
            f'<text class="eyebrow mono" x="{x + 14 + bw / 2:.1f}" y="{y + 25}" text-anchor="middle" fill="{color}">{badge}</text>\n'
            f'<text class="title" x="{x + 14}" y="{y + 52}">{title}</text>\n'
            f'<text class="body" x="{x + 14}" y="{y + 70}">{line1}</text>\n'
            f'<text class="body" x="{x + 14}" y="{y + 85}">{line2}</text>\n'
            f'<text class="meta mono" x="{x + 14}" y="{y + 104}">{footer}</text>\n'
        )

    return svg_shell(
        cls="himmel-tracks",
        height=height,
        title="himmel: start with Guarded Core, add optional tracks later",
        desc=(
            "Modular adoption path in himmel: start with Guarded Core (--scope project) for isolated "
            "worktrees, secret and destructive guards, local git checks, local web UI, and clean uninstall; "
            "optionally add Independent Review, Shifts and Spend Guard, Parallel Fleet, or Second Brain and Mobile."
        ),
        header_left="Start with Core, add only the tracks you want",
        header_right="Every optional track turns off cleanly",
        footer_left="No Obsidian vault or Telegram bot needed to use core guards, cross-model review, or parallel workers.",
        footer_right="Uninstall removes everything",
        defs=defs,
        body="".join(parts),
    )


def render_measured_metrics():
    height = 384
    bar_w = 414

    cards = [
        (
            22,
            62,
            "PRs reviewed",
            "6,260",
            4620 / 6260,
            None,
            "var(--hc-accent)",
            "Tested on our own PRs: 4,620 surfaced 34,641 findings.",
            "33,513 decided by author (fix, defer, reject); 1,128 open.",
            "PRs building himmel itself · as of 2026-12-06",
        ),
        (
            488,
            62,
            "Useful second-model findings",
            "75.2%",
            0.752,
            (0.730, 0.773),
            "var(--hc-ok)",
            "Authors agreed with ~3 in 4 findings — signal, not noise.",
            "4,116 of 5,477 decided findings across 649 PRs.",
            "codex:gpt-6.2-sol · 95% CI 73.0–77.3% · as of 2026-12-06",
        ),
        (
            22,
            200,
            "Context served from cache",
            "97.6%",
            0.976,
            None,
            "var(--hc-ok)",
            "Repeated input came from cache instead of re-sending.",
            "Keeps long runs faster and cheaper; checked hourly.",
            "166 sessions (0.85B tokens) · cache-health-cadence.sh",
        ),
        (
            488,
            200,
            "Tricky bugs caught before merge",
            "46.8%",
            0.468,
            (0.333, 0.608),
            "var(--hc-warn)",
            "Caught 22 of 47 hard-to-spot bugs (past escapes + clones).",
            "Real subtle bugs caught; tests &amp; human review still matter.",
            "claude + codex · exact-match · 95% CI 33.3–60.8% · 2026-11-22",
        ),
    ]

    parts = []
    for x, y, title, value, ratio, ci, color, line1, line2, meta in cards:
        bx = x + 18
        by = y + 46
        fill_w = round(bar_w * ratio, 1)
        parts.append(
            f'<rect class="card" x="{x}" y="{y}" width="450" height="126" rx="10"/>\n'
            f'<text class="title" x="{bx}" y="{y + 30}">{title}</text>\n'
            f'<text class="num" x="{x + 432}" y="{y + 34}" text-anchor="end" fill="{color}">{value}</text>\n'
            f'<rect class="track" x="{bx}" y="{by}" width="{bar_w}" height="12" rx="6"/>\n'
            f'<rect x="{bx}" y="{by}" width="{fill_w}" height="12" rx="6" fill="{color}"/>\n'
        )
        if ci is not None:
            lo_x = round(bx + bar_w * ci[0], 1)
            hi_x = round(bx + bar_w * ci[1], 1)
            mid_y = by + 6
            parts.append(
                f'<line class="ci" x1="{lo_x}" y1="{mid_y}" x2="{hi_x}" y2="{mid_y}"/>\n'
                f'<line class="ci" x1="{lo_x}" y1="{by - 2}" x2="{lo_x}" y2="{by + 14}"/>\n'
                f'<line class="ci" x1="{hi_x}" y1="{by - 2}" x2="{hi_x}" y2="{by + 14}"/>\n'
            )
        parts.append(
            f'<text class="copy" x="{bx}" y="{y + 78}">{line1}</text>\n'
            f'<text class="body" x="{bx}" y="{y + 95}">{line2}</text>\n'
            f'<text class="meta mono" x="{bx}" y="{y + 114}">{meta}</text>\n'
        )

    return svg_shell(
        cls="himmel-metrics",
        height=height,
        title="himmel: measured results on real pull requests",
        desc=(
            "Four verified metrics from himmel's own development: 6,260 PRs reviewed (4,620 surfaced 34,641 findings, "
            "33,513 decided by the author and 1,128 open as of 2026-12-06); 75.2% useful second-model findings on "
            "codex:gpt-6.2-sol (4,116 of 5,477 decided findings across 649 PRs, 95% CI 73.0 to 77.3%); "
            "97.6% context served from cache across 166 sessions (0.85B tokens); and 46.8% tricky bugs caught "
            "before merge (22 of 47 hard-to-spot bugs matched on an exact-match check, 95% CI 33.3 to 60.8%, as of 2026-11-22)."
        ),
        header_left="Measured on real PRs, not promised",
        header_right="Real sample counts · 95% confidence intervals",
        footer_left="Catches 46.8% of hard-to-spot bugs (53.2% still need tests and humans). Token counts only — no guessed dollars.",
        footer_right="docs/evals/README.md",
        body="".join(parts),
    )


def render_what_runs_where():
    height = 368
    defs = (
        '  <marker id="hw-arr" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">\n'
        '    <path d="M 1 1.5 L 8.5 5 L 1 8.5 z" fill="var(--hc-wire)"/>\n'
        '  </marker>\n'
    )

    parts = []
    parts.append(
        '<path class="wire" d="M 304 170 H 335" marker-end="url(#hw-arr)"/>\n'
        '<path class="wire" d="M 339 198 H 308" marker-end="url(#hw-arr)"/>\n'
        '<path class="wire-dash" d="M 621 184 H 652" marker-end="url(#hw-arr)" marker-start="url(#hw-arr)"/>\n'
        '<text class="meta mono" x="638.5" y="174" text-anchor="middle">opt</text>\n'
    )

    places = [
        (
            22,
            "card-hi",
            False,
            "1 · YOUR PROJECT",
            138,
            "var(--hc-accent)",
            "var(--hc-accent-bg)",
            "Your Adopted Repo",
            "--scope project",
            [
                "Local hooks (.env, rm -rf, main)",
                "Isolated git worktrees per task",
                "Commit &amp; push safety checks",
                "PR CI &amp; reviewer merge gate",
            ],
            "Lightweight guards inside each repo",
        ),
        (
            339,
            "card-ok",
            False,
            "2 · SHARED ENGINE",
            144,
            "var(--hc-ok)",
            "var(--hc-ok-bg)",
            "Shared ~/himmel Clone",
            "installed once on your machine",
            [
                "Local web UI (himmelctl ui)",
                "/pr-check cross-model review",
                "Chief, parallel fleet &amp; /afk-shift",
                "Install, upgrade &amp; clean uninstall",
            ],
            "Shared tools &amp; orchestration",
        ),
        (
            656,
            "card",
            True,
            "3 · OPTIONAL · luna vault",
            188,
            "var(--hc-warn)",
            "var(--hc-warn-bg)",
            "Optional Second Brain",
            "luna install profile",
            [
                "Cross-project Obsidian vault",
                "Cross-session markdown handovers",
                "Local qmd search &amp; graphify maps",
                "Optional Telegram mobile alerts",
            ],
            "Not required — turn on anytime",
        ),
    ]

    for x, card_cls, dashed, badge, bw, color, bg, title, sub, items, pill in places:
        dash_attr = ' stroke-dasharray="5 3"' if dashed else ""
        parts.append(
            f'<rect class="{card_cls}" x="{x}" y="64" width="282" height="238" rx="11"{dash_attr}/>\n'
            f'<rect x="{x + 14}" y="78" width="{bw}" height="20" rx="10" fill="{bg}" stroke="{color}" stroke-width="1"/>\n'
            f'<text class="eyebrow mono" x="{x + 14 + bw / 2:.1f}" y="91" text-anchor="middle" fill="{color}">{badge}</text>\n'
            f'<text x="{x + 14}" y="121" font-size="14.5" font-weight="700" fill="var(--hc-ink)">{title}</text>\n'
            f'<text class="sub mono" x="{x + 14}" y="138">{sub}</text>\n'
            f'<line class="divider" x1="{x + 14}" y1="150" x2="{x + 268}" y2="150"/>\n'
        )
        for i, item in enumerate(items):
            iy = 172 + i * 22
            parts.append(
                f'<circle cx="{x + 20}" cy="{iy - 3.5}" r="2.8" fill="{color}"/>\n'
                f'<text class="copy" x="{x + 32}" y="{iy}">{item}</text>\n'
            )
        pill_fill = "var(--hc-panel)" if dashed else bg
        pill_stroke = "var(--hc-line)" if dashed else color
        pill_text = "var(--hc-muted)" if dashed else color
        parts.append(
            f'<rect x="{x + 14}" y="262" width="254" height="26" rx="7" fill="{pill_fill}" stroke="{pill_stroke}" stroke-width="1"/>\n'
            f'<text class="chip-text" x="{x + 141}" y="279" text-anchor="middle" fill="{pill_text}">{pill}</text>\n'
        )

    return svg_shell(
        cls="himmel-where",
        height=height,
        title="himmel: what runs where",
        desc=(
            "Three places in a himmel setup: Your Adopted Repo (--scope project) holds lightweight local hooks, "
            "isolated worktrees, commit/push checks, and the PR merge gate; the Shared ~/himmel Clone holds the "
            "shared engine on your machine (local UI, /pr-check review engine, chief/worker fleet, /afk-shift, "
            "and install/upgrade/uninstall); and the Optional Second Brain (luna install profile) adds an Obsidian "
            "vault for cross-session handovers, qmd search, graphify maps, and Telegram mobile alerts."
        ),
        header_left="What runs where",
        header_right="Per-repo guards · shared local engine · optional vault",
        footer_left="Clone ~/himmel once, protect as many repos as you like, and keep every tool local to your machine.",
        footer_right="Linux · macOS (Beta)",
        defs=defs,
        body="".join(parts),
    )


CHARTS = {
    "safety-layers.svg": render_safety_layers,
    "modular-tracks.svg": render_modular_tracks,
    "measured-metrics.svg": render_measured_metrics,
    "what-runs-where.svg": render_what_runs_where,
}


def main():
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--out-dir", default=os.path.join(root, "docs", "assets"))
    args = ap.parse_args()
    os.makedirs(os.path.abspath(args.out_dir), exist_ok=True)
    for name, fn in CHARTS.items():
        path = os.path.join(args.out_dir, name)
        with open(path, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(fn())


if __name__ == "__main__":
    main()
