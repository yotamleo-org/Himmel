# Salus — the medical-vault profile

**Salus** (the Roman goddess of health, safety, and well-being) is the medical
second-brain profile of the luna template: a local, private, PHI-safe
health-record vault. It is the public-facing product name for the medical-vault
tooling (a private instance — e.g. a personal medical vault — is one
deployment of the Salus profile).

This directory is a **PHI-free overlay** applied on top of the base luna
second-brain scaffold. It contains zero personal data — only schemas, a generic
skill runbook, the egress-floor hook, and templates.

## What the overlay adds
- `.claude/skills/medic/SKILL.md` — the FILE + QUERY medic skill (non-diagnostic).
- `.claude/hooks/block-cloud-egress.sh` — the Posture-A PHI-egress floor.
- `_skin-photo-archive.md` — region-tagged skin-photo index (schema, zero rows).
- `_media/skin/.gitkeep` — the photo store.
- `_derm-visit-prep.template.md` — clinic-visit prep template.
- `_CLAUDE.salus.md` — medical posture block, appended to the vault's `_CLAUDE.md`.
- `_CLAUDE.salus-floors.md` — which egress floor loads for which harness, appended
  once to the vault's `_CLAUDE.md`.
- `.salus-profile` — marker dropped at the vault root so `upgrade.sh` knows this
  vault is on the medical profile and may carry medic-asset updates.
- `.salus` — the PHI guard marker, dropped alongside
  `.salus-profile` (never overwritten if already present). This is the marker
  the lane launcher guard (`claude-lane.sh`) and the hermes
  parity guard test for before refusing a cloud launch from this vault.

## How to create a Salus vault
Copy the base `luna-second-brain` template, then:

```bash
bash scripts/setup.sh --medical      # base setup + apply the salus overlay
```

`--medical` applies this overlay AFTER the base scaffold. The `_`-root scaffolds
(`_skin-photo-archive.md`, `_media/skin/`, the derm-prep template) are written on
**scaffold-new only** — `upgrade.sh` never overwrites them on an existing vault.

## The profile's check answers in every case
`.claude/settings.json` starts the egress floor before every tool. From Claude Code
2.1.295 on, a check that crashes, hangs or is missing refuses the call. An older
Claude Code ignores that field, so update it first.

An existing vault keeps its own settings file. Setup and upgrade print the entry it
needs: the quoted command, `"timeout": 15` and `"onFailure": "block"`.

If every call is refused, the check itself is broken. From a terminal outside the
session, in the vault, run:

```bash
bash scripts/setup.sh --medical      # puts the check's file back
```

If calls are still refused, close the session and repair the check from the terminal:
`bash` must be found, the entry must be the one setup prints, and the check must answer
within its time limit. Leave `onFailure` in: without it a broken check lets calls
through. Do no medical work until calls go through again.

## Trusted processors
Interactive inference may run on Claude, Codex and Google Antigravity (`agy`, the
Gemini harness; operator decision 1259). API-key Gemini and untrusted clouds stay
denied. The overlay installs no repo-local `.agents/hooks.json`: Antigravity hooks
come from the user-scope backstop. It is opt-in: before Antigravity opens a medical
vault, run `install-antigravity-backstop.sh --enable-global` or work in a Himmel
Antigravity profile.

## Safety invariant
Salus and this overlay contain **zero PHI**. All personal health data lives only
in the private vault instance, never in the template.
