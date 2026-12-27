---
description: Diagnose the health of a himmel install. Use when hooks, lanes or plugins misbehave.
---

Run `himmel-doctor` to surface the field problems that bite himmel installs. Each check (`C1-guardrail` through `C42-sweep-health`) prints its finding and remedy; the ids and what each looks for are in `scripts/himmel-doctor.sh`. The C7 merged-PR worktree scan is read-only and points to `/clean`; the C42 alarm lines come from `bash scripts/worktree.sh prune --health`. Install detail for the tool-presence gaps: `docs/setup/new-machine.md`.

It is read-only EXCEPT `--fix`, which re-bakes the user-level guardrail hooks via `setup-hooks.sh --guardrail-mode global` (`scripts/himmel-doctor.sh`). The old `C1-node` check is retired; the remaining check ids were deliberately NOT renumbered.

This command runs from **any directory** — resolve the himmel checkout the same
way `/himmel-ops:himmel-update` does, then run the doctor:

```bash
# Resolve the himmel checkout: $HIMMEL_REPO -> git toplevel -> canonical -> error.
REPO="${HIMMEL_REPO:-}"
[ -n "$REPO" ] && [ -f "$REPO/scripts/himmel-doctor.sh" ] || REPO="$(git rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$REPO" ] || [ ! -f "$REPO/scripts/himmel-doctor.sh" ]; then
  for c in "$HOME/Documents/github/himmel" "$HOME/Documents/github/Himmel" "$HOME/github/himmel" "$HOME/github/Himmel"; do
    [ -f "$c/scripts/himmel-doctor.sh" ] && { REPO="$c"; break; }
  done
fi
[ -f "$REPO/scripts/himmel-doctor.sh" ] || { echo "ERR: cannot locate himmel checkout — set HIMMEL_REPO" >&2; exit 1; }

bash "$REPO/scripts/himmel-doctor.sh"                       # report only
bash "$REPO/scripts/himmel-doctor.sh" --fix                 # also re-bake the guardrail (C1-guardrail) node wiring
bash "$REPO/scripts/himmel-doctor.sh" --file-issue --repo owner/name   # file ONE consolidated public GitHub issue
```

Drive the operator interaction yourself: run the report; if there are FAIL/WARN
findings, summarize them, then ASK the operator whether to (a) heal the node
wiring (`--fix`) and/or (b) file a consolidated GitHub issue. Only on a yes re-run
with `--fix` / `--file-issue --repo <public-repo>`. The issue repo resolves from
`--repo` → `$HIMMEL_DOCTOR_ISSUE_REPO` → the github `origin` slug; for the
operator's himmel, that public mirror is `yotamleo/Himmel`. Exit code is 1 if any
FAIL finding is present (0 otherwise), so a `--fix` re-run that clears C1-guardrail returns 0.
