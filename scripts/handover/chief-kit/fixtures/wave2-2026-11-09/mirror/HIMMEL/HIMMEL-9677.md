---
key: "HIMMEL-9677"
type: "Bug"
status: "To Do"
statusCategory: "To Do"
priority: "High"
labels: ["core","over-cap","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-08T21:06:20.142+0100"
updated: "2026-11-10T22:24:44.185+0100"
resolution: "Done"
resolved: "2026-11-10T22:24:44.167+0100"
sector: "Knowledge & steering"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9740","relates to HIMMEL-9742"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9677.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9677: Knowledge & steering: the graph refresh runs in a trusted workspace, chunks stop failing

## Description

Impact
Sessions searching the himmel code graph see stale meaning: nothing merged since the last good refresh is in its semantic layer. The scheduled refresh fails every run, and the doctor shows it as two unrelated warnings (C16 status, C70 graph semantic).
What
The scheduled graph refresh runs its Claude extraction in a workspace that its own Claude config trusts. A refresh where every chunk fails then says why, instead of a bare exit code.
Why
Decision 443 puts graph and qmd fixes among the most critical: without them sessions work nearly blind. At the last run 213 of 213 semantic chunks failed and 451 files produced no nodes. C70 reads 70 files unstamped against a bound of 50.
Plan
1. Reproduce: a fixture graphify config dir with no trust entry for the checkout makes the refresh fail on every chunk (RED).
2. Seed hasTrustDialogAccepted for the himmel checkout, and for the scratch copy the refresh extracts from, wherever the graphify config dir is set up. Or run the extraction so that it needs no workspace trust. Pick the smaller safe change.
3. When every chunk fails, the refresh prints the trust line, not just graphify --update failed and rc=2.
4. The doctor's C16/C70 hint names this cause when the log shows the trust line.
DoD
- The fixture refresh fails at the base and passes at the head.
- The station's next HIMMEL-GraphMap-Himmel run exits 0 with a non-zero semantic node count.
- himmel-doctor.sh --only C70 reads OK after that run.
- An all-chunks-failed run names the trust cause in its log.
Proof
- RED case: a fixture graphify config dir with no trust entry for the checkout makes the refresh fail on every chunk at the base, and the log shows only graphify --update failed. At the head the same fixture refresh passes.
- Negative control: an all-chunks-failed run that is not about trust still exits non-zero at the head, and its log now names the cause line it saw.
- Live check: the station's next HIMMEL-GraphMap-Himmel run exits 0 with a non-zero semantic node count, and himmel-doctor.sh --only C70 reads OK after it. Both outputs are pasted on this ticket.
Agent detail
Evidence: ~/.claude/graphmap-cadence/graphmap-himmel.log. Each chunk runs claude -p under ~/.claude-graphify and exits 1 with: Ignoring 167 permissions.allow entries from .claude/settings.json: this workspace has not been trusted ... or set projects["/home/fixture/Documents/github/himmel"].hasTrustDialogAccepted: true in /home/fixture/.claude-graphify/.claude.json. It extracts from TMP_DIR/graphify-refresh-himmel-*, a scratch copy.
Files: scripts/graphify/refresh-graph-map.sh, the graphify config-dir setup it uses, scripts/himmel-doctor.sh (C16/C70), and their tests. Writing into a Claude config file is a settings change: the setup script does it at install, never an agent by hand. Related tickets, which do not cover this cause: HIMMEL-9215 (login token rotation), HIMMEL-9546 (lane shim breaker).

## Comments

### Yotam Leopold — 2026-11-08T21:06:21.135+0100

Filed over the v1.1.3 cap (15/15 open residuals): raw create; cap is a warning

### Yotam Leopold — 2026-11-09T02:04:17.866+0100

Corrected root cause (2026-11-09, station OVERLORD8). Workspace trust is not what breaks the run. The "Ignoring 167 permissions.allow entries ... not been trusted" lines are a stderr warning only.
Repro, run in the himmel checkout with CLAUDE_CONFIG_DIR=~/.claude-graphify and no trust entry:
- Before the reseed, claude -p --output-format json exited 1. The stderr held only the trust lines. The JSON envelope said: Failed to authenticate: OAuth session expired and could not be refreshed.
- After bash scripts/graphify/seed-claude-config.sh re-copied ~/.claude/.credentials.json, the same untrusted call returned ok, is_error=false.
Two causes:
1. The OAuth credentials are copied into a second config dir. seed-claude-config.sh copies .credentials.json into ~/.claude-graphify. When either copy refreshes, it rotates the refresh token, so the other copy can expire. Seen on 11-08: seeded at 13:20:22, the profile rewrote its creds at 13:22:30, every chunk failed, and the main ~/.claude creds moved on at 01:27 on 11-09.
2. graphify hides the real error. graphify/llm.py:1986 builds the message as detail = proc.stderr.strip() or cli_error, so a non-empty stderr (the trust lines) hides the envelope's auth error. This is why the log blamed trust.
Suggested plan change: drop step 2 (seeding the trust flag). Instead (a) make the claude-cli backend authenticate with a non-rotating token (CLAUDE_CODE_OAUTH_TOKEN from ~/.himmel/secrets/claude-oauth-token, which the runner already loads when the file is present; the file is absent on this station), or reseed right before each chunk batch, and (b) upstream a graphify fix that prefers cli_error over stderr when both are set.
Station state: reseeded, and a manual HIMMEL-GraphMap-Himmel run started at 01:5x is extracting with its chunks succeeding.
