# Vendored files in i-have-adhd@himmel

Vendored-file inventory for i-have-adhd@himmel. The pin row, the
list of what was left out and the cost numbers are in `README.md`.

Everything below is copied VERBATIM. Do not edit vendored prose: a local edit
makes the next re-vendor a merge instead of a copy. himmel's own framing lives
in `README.md` and `docs/`, never inside a vendored file.

vendored_from=ayghri/i-have-adhd@08ef2113990e2578f5f3097763211f0d53dc0f87 path=.claude-plugin/plugin.json
vendored_from=ayghri/i-have-adhd@08ef2113990e2578f5f3097763211f0d53dc0f87 path=hooks/hooks.json
vendored_from=ayghri/i-have-adhd@08ef2113990e2578f5f3097763211f0d53dc0f87 path=hooks/always-on.mjs
vendored_from=ayghri/i-have-adhd@08ef2113990e2578f5f3097763211f0d53dc0f87 path=hooks/always-on.sh
vendored_from=ayghri/i-have-adhd@08ef2113990e2578f5f3097763211f0d53dc0f87 path=skills/i-have-adhd/SKILL.md
vendored_from=ayghri/i-have-adhd@08ef2113990e2578f5f3097763211f0d53dc0f87 path=LICENSE

Upstream publishes no release tag, so the pin is a commit, watched by the
`commit_head` row in `scripts/upstreams.json`. Repair is a reviewed re-copy of
the files above at a new commit. Re-pin: moved 1ecea199 to 08ef2113; five of the six
vendored files are byte-identical at both commits, and hooks/hooks.json was re-copied
(the SessionStart command falls back to its first argument for the plugin root).
The one local adaptation is the `version` in `.claude-plugin/plugin.json` (`0.4.6`
here, `0.4.1` upstream), raised for the plugin-version gate; see `README.md`.
