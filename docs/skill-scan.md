# Scan skills for hostile instructions

`himmelctl skill-scan` runs NVIDIA's SkillSpector over every skill in a
project, or over a skill you are about to adopt, and tells you which ones to
read before you trust them. A skill is a folder with a `SKILL.md`; it is text
your agent follows, so a planted instruction in it can steer the agent.

## Install SkillSpector

Install it from the NVIDIA GitHub repository at a pinned revision (v2.13.9),
and nowhere else:

```bash
uv tool install git+https://github.com/NVIDIA/skillspector.git@9af01233e8f77a83c230829787e243e56d5c24e7
```

Never install it from the public Python package index. A package with the same
name there is a malicious clone that sends your host, user and working folder
to a third party (OSV MAL-2026-6561). Himmel's lint refuses any line that points
at it. Install in a throwaway sandbox or a test VM if you can.

## Scan a project

```bash
himmelctl skill-scan                    # skills under the current folder
himmelctl skill-scan ~/code/app ~/.claude/skills
himmelctl skill-scan ./vendor/candidate-skill   # before adopting a skill
```

Each path is a root. For every root it prints how many skills it found and how
many were clean, had findings, were blocked, or were not scanned, then the
folder holding the JSON reports (`~/.himmel/skill-scan/<timestamp>`, or
`--report-dir <dir>`). The folder is private to you (mode 700). The output
never prints finding text, but a report can quote the line it flagged, so treat
the reports like the skill's own files.

| Exit | Meaning |
|---|---|
| 0 | Every skill scanned and nothing was found |
| 1 | At least one finding: read each flagged line before using the skill |
| 2 | Something was **not scanned**: SkillSpector is missing, a path has no skills, or Stage 2 was refused |
| 4 | Stage 2 found a HIGH finding nobody has acknowledged |

Exit 2 wins over exit 4 when a run has both an unscanned target and an
unacknowledged HIGH finding.

What counts as a skill: a folder holding a `SKILL.md`, found up to six folders
below each path. It is scanned as one unit, so skills nested inside it are not
listed separately. Symbolic links to folders are not followed, so scan a linked
skill by giving its real path. A folder that cannot be read counts as not
scanned.

A missing SkillSpector prints `NOT SCANNED` and exits 2. It never reports
`clean`.

## Stage 1 and Stage 2

**Stage 1** is the default. It is a static scan: pattern checks on the skill's
files, with no model call. Its one network call sends lockfile package names
and versions to api.osv.dev to look for known vulnerabilities. A Stage 1
finding is advice: read the flagged line.

**Stage 2** (`--stage2`) adds an AI review that filters Stage 1's false
positives and catches what patterns miss. It needs an API key you export in the
shell that launches `himmelctl`:

```bash
export SKILLSPECTOR_PROVIDER=anthropic ANTHROPIC_API_KEY=...   # or
export SKILLSPECTOR_PROVIDER=nv_build NVIDIA_INFERENCE_KEY=...
himmelctl skill-scan --stage2 ./vendor/candidate-skill
```

Keys are never read from a `.env` file. Stage 2 never uses a Claude
subscription: any other provider, an unset provider or a missing key is refused
and nothing is scanned. A HIGH finding that survives Stage 2 exits 4. Read the
flagged line in the report, then record its `match_fingerprint` on its own line
in `<report>.ack` and scan again with the same `--report-dir`, so the scan finds
the acknowledgment.
