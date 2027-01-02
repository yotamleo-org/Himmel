## 2A. Upgrade the installed vendor CLIs

Do this BEFORE the branch work — it produces no repo diff, so it must not
influence whether a PR gets opened. Per probe entry collected above:

```bash
bash scripts/upstreams/apply-tool-upgrade.sh <name> <target-version> --unattended
```

With `--dry-run`, add `--dry-run` to each call — it must not touch the
operator's installed CLIs.

**Always pass the target version** from the guard's BEHIND line. Without it the
script cannot tell "already the newest release" from "the upgrade silently did
nothing" — both look like an rc-0 command and an unchanged version — so it
reports rc 1 with the claim marked unverified instead of guessing. With the
target it knows, and not reaching it is a hard rc 4, unless the release is still too young (rc 3).

**Always pass `--unattended`.** It is the policy gate: it refuses any entry not
marked `upgrade.unattended: true` in the registry. Dropping the flag would
silently overrule an operator decision, in either direction.

Read the flag from the registry — do not assume which entries are gated. As of
2026-07-28 `rtk` is `unattended: true`: the operator explicitly approved that
day, overriding its Tier B default. rtk's entry note records why the reservation existed (BEHIND
is normally its intended steady state; its known git-diff rewrite bug is unfixed upstream) and what
makes unattended acceptable anyway (`upgrade-rtk.sh` backs up, smoke-tests, and
rolls back; `rtk-hook-guard.sh` is fail-OPEN so a broken rtk stops rewriting
Bash rather than blocking it). Flipping that field back to `false` is the
supported way to return rtk to operator-triggered — expect an rc 3 SKIP then.

| rc | meaning | do |
|----|---------|-----|
| 0 | upgraded — prints `UPGRADE <name> <old> -> <new>` | continue |
| 1 | already current | continue |
| 2 | usage / registry / **tool not installed** | report, continue with the others — this script upgrades, it never bootstraps |
| 3 | SKIP — no `upgrade` block, or operator-triggered only | report it in the run summary with the version gap so the operator can decide; do NOT re-run without `--unattended` |
| 3, last line has `eligible at` | SKIP — the release is still too young | put it under `skipped:` with that time; nobody has to act, a later run takes it |
| 4 | ran but the version did NOT advance | **report loudly** — the toolchain is now suspect; name the tool and the version it is stuck on |

An rc 3 is not a failure. Without an `eligible at` line it means the entry is gated to the operator. Surface
only that kind as a line they can act on:
`<tool> <old> -> <new> available; operator-triggered: bash scripts/upstreams/apply-tool-upgrade.sh <tool>`

No entry is gated today (rtk is `unattended: true`), so rc 3
without an `eligible at` line should not appear from the cadence — if it does, someone gated an entry
deliberately and the run summary is how they learn it fired.

Never edit `scripts/upstreams.json` to flip an entry's `unattended` flag to get
past an rc 3. That flag is an operator decision, not an obstacle.
