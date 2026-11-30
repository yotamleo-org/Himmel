---
key: "HIMMEL-8597"
type: "Bug"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-01T13:44:28.884+0100"
updated: "2026-11-11T02:28:12.451+0100"
resolution: "Done"
resolved: "2026-11-11T02:27:50.712+0100"
sector: "Safety & enforcement"
links:
  blocks: []
  blocked_by: []
  relates: []
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-8597.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-8597: Safety & enforcement: the config-loss and release-queue doctor checks never cry wolf outside the checkout

## Description

Impact
A doctor run started outside the himmel checkout reports C74-config-keys WARN ".env: deleted (<every key>)" and C84-release-queue WARN "release state for v1.1.3 reads UNKNOWN". It then tells the operator to restore config or run config-audit.sh accept. Nothing was lost. An accept run from the wrong directory would save a snapshot with no .env keys as the new baseline, and C74 would then miss a real loss. The false C84 tells the chief the release manager cannot be woken.
What
The doctor resolves the set's .env, and the release state it reads, from the himmel checkout, never from the caller's current directory.
- scripts/lib/config-audit.sh _ca_env_file falls back to _load_dotenv_envfile "", which resolves .env relative to the current directory. From a non-repo cwd (the luna handover bucket, which a chief session often sits in) the .env of the set is absent, so every watched .env key reads as deleted.
- scripts/himmel-doctor.sh check_c84_release_queue / _c84_release_state load JIRA_PROJECT_KEY and HANDOVER_DIR through the same cwd-relative lookup, so from the luna bucket the release state reads UNKNOWN while a direct jira release state v1.1.3 --json from the checkout reads OK.
Seen 2026-11-01 by chief ND:
- From cwd /home/fixture/Documents/luna/handovers/yotamleo/himmel: C74-env-keys: no .env to check together with WARN C74-config-keys: .env: deleted (ALIBABA_QUOTA_AK, ... 52 keys).
- From cwd /home/fixture/Documents/github/himmel, two minutes later: OK C74-config-keys: no config file lost a key since the last snapshot.
- The file /home/fixture/Documents/github/himmel/.env was present throughout (5113 bytes, unchanged since 10-31).
Seen again 2026-11-09 by chief WD:
- A chief-wait.sh started while the chief shell sat in the luna bucket raised WAKE doctor ... C74-config-keys,C84-release-queue.
- From that cwd: C74-env-keys "no .env to check", C74-config-keys ".env: deleted (58 keys)", C84 "release state for v1.1.3 reads UNKNOWN (release.json for v1.1.3 is missing or does not verify)".
- From /home/fixture/Documents/github/himmel minutes later: C74 all OK and C84 OK. The .env was present throughout (114 lines, mtime 2026-11-08 17:11).
- The chief asked the operator on Telegram whether the .env was deleted on purpose: a wasted operator turn.
Why
A false "every secret deleted" alarm costs an operator turn and invites a restore. A wrong-cwd accept silently disables the loss alarm that HIMMEL-8401 added. A false C84 hides whether the release manager queue is live. The waiter runs the doctor from wherever the chief started it, so every chief that changes directory hits this.
Plan
1. Resolve the set's .env from the himmel checkout root: HIMMEL_REPO, else the script's own repo, never cwd. Apply it in config-audit.sh and in the doctor's C74 and C84 reads.
2. When no .env resolves, the check reports UNKNOWN (no file found), never "deleted".
3. accept refuses when the .env of the set does not resolve.
DoD
- From a non-repo cwd, C74-config-keys and C84-release-queue read the same as from the checkout.
- accept from a non-repo cwd refuses with exit code 1 and leaves watch.json unchanged.
Proof
RED → GREEN:
- A suite row runs himmel-doctor.sh --only C74 with cwd set to a temp dir outside the repo and a fixture set holding a .env. It fails on main ("deleted"), and passes after the fix (OK).
- A second row runs accept from that temp dir, expects exit code 1, and asserts the watch.json bytes are unchanged.
- A third row runs himmel-doctor.sh --only C84 from the same temp dir with a fixture release root and the HIMMEL_DOCTOR_RM_STATE_PROBE seam. It must read the same as from the checkout.
Agent detail
Related: HIMMEL-8470 (a config restore never writes another clone's .env), HIMMEL-8401 (config-loss alert, merged as 95c9d1318), HIMMEL-8997 (accept copies only the himmel .env, from any directory). Found by doctor WARN triage in the ND chief session; recurred in WD on 2026-11-09. Operator 2026-11-09 WD, typed in the WD console: "yes file a ticket for it place it in 1.1.3".

## Comments

### Yotam Leopold — 2026-11-01T15:26:33.485+0100

Recurred 2026-11-01 14:25Z (chief NF): the chief waiter (chief-wait.sh) was started from a luna-bucket cwd, so its doctor tick woke the chief with WAKE doctor C74-config-keys and the same 52-key false ".env: deleted". A re-run from the himmel checkout reads OK. The waiter path is a second trigger: a waiter started from any non-repo cwd makes the chief chase a false secret-loss alarm.

### Yotam Leopold — 2026-11-02T06:06:33.912+0100

[release-ruling R-v1.1.3-2042] RULING R-v1.1.3-2042 Q-v1.1.3-2097 REVERSION HIMMEL-8597 keep v1.1.4→v1.1.4 KEEP next sector=Safety & enforcement — receipt: O-v1.1.3-0156 (decision 435) names HIMMEL-8597 for keep in v1.1.4 and covers this request exactly. Jira already shows fixVersion v1.1.4, so membership does not change. No ruling is in effect for the key and version, so this supersedes nothing.
Authority: operator O-v1.1.3-0156. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-05T12:49:03.574+0100

It happened again on 2026-11-05 at about 12:4xZ, and this time it also hit C84.
The chief's waiter ran the doctor with its working directory inside the luna repo. Two checks then warned:
- C74-config-keys reported .env: deleted and listed all ~55 keys. In the same run, C74-env-keys said "no .env to check".
- C84-release-queue reported that release state for v1.1.3 reads UNKNOWN.
I re-ran himmel-doctor.sh --only C74 and --only C84 from /home/fixture/Documents/github/himmel. Every row read OK. The himmel .env is present, and the snapshot shows no lost key.
Cause. _load_dotenv_envfile falls back to the git root of the working directory, and the release state lookup resolves its path the same way.
What it costs. A doctor WAKE that lists 55 secret keys as deleted is exactly the wolf this ticket is about, and it reaches the chief through the waiter.
Fix asked for. The doctor should resolve the himmel checkout from its own script path, not from the working directory.

### Yotam Leopold — 2026-11-09T03:30:17.953+0100

[release-ruling R-v1.1.3-3356] RULING R-v1.1.3-3356 Q-v1.1.3-3521 REVERSION HIMMEL-8597 move v1.1.4→v1.1.3 MOVE current sector=Safety & enforcement — receipt: Operator ruling. HIMMEL-8597, a Medium bug in To Do, moves from v1.1.4 to v1.1.3 under O-v1.1.3-0373 (decision 870). That record names HIMMEL-8597 with op move from v1.1.4 to v1.1.3, so it covers this request exactly. The chief reads it as extending the ticket with the C84 half, so the doctor reads .env and the release state the same way from any directory. O-v1.1.3-0373 is the operator's newest word on the key. It replaces the bulk keep in v1.1.4 under O-v1.1.3-0156 that R-v1.1.3-2042 applied. R-v1.1.3-2042 is the ruling in effect for the key in v1.1.4, so this supersedes it. No ruling is in effect for the key in v1.1.3. The ticket becomes an open in-key of v1.1.3, so READY row 2 needs it terminal before the tag.
Authority: operator O-v1.1.3-0373. Audit copy; the release ledger is the record.
