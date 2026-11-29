---
key: "HIMMEL-9622"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "High"
labels: ["core","operator-directed","residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-08T04:50:13.841+0100"
updated: "2026-11-22T01:12:55.804+0100"
resolution: "Done"
resolved: "2026-11-11T07:05:41.130+0100"
sector: "Planning & tracking"
links:
  blocks: ["HIMMEL-9564"]
  blocked_by: []
  relates: ["relates to HIMMEL-9616","relates to HIMMEL-9724","relates to HIMMEL-9853"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9622.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9622: Planning & tracking: no chief park or drop without operator words or a checked wake

## Description

Impact
A chief parks, holds or abandons tickets the operator asked for, and the operator finds out days later. The HIMMEL-9616 audit (specs/audits/VE-chief-give-ups-2026-11-08.md in the state bucket) found 31 wrong dispositions in 385 over 14 days. Almost none was a close. They were a refused request nobody asked again, a stop condition the chief wrote and later read as the operator's, or a hold copied forward by up to 79 chief generations with nothing to end it. Six operator-asked tickets are being worked right now with no version at all.
What
One structural check at the two places a give-up happens: the release request, and the hold line.
1. At request time. jira release request refuses an INTAKE or REVERSION for a ticket labelled operator-directed, or of priority High or above, unless it names --decision <n>, which must point to a verbatim decision file under specs/decisions. The same call writes the O- record from that file (text and hash), so the release manager can admit what the operator said. Decision 454 ("keep but yes only high or critical", 11-02) becomes a standing O- record for High and Critical admits into the current version.
2. Refusal wakes. A BACKLOG ruling on such a request wakes the chief with the key, the ruling id and the fix the ruling states (this is HIMMEL-8674 defect 1, which the operator ruled a bug on 11-02).
3. At hold time. A pool-disposition: <key> question|close|hold|park line for a current-version or operator-directed ticket must carry authority=<O- record or decision-n> (checked against specs/decisions and operator.jsonl), or wake=<event> that the waiter checks: a PR merged, a date, a key Done, a file present. A line with neither counts as unhandled (HIMMEL-9493 plan 1). It shows on Blocked on you with its age in chief generations. A line whose wake has fired, or whose cited PR is not ours (795, 796), is flagged stale.
4. A park whose stated authority is a chief reading line rather than the operator's verbatim words is refused. The 9264 case: decision 721 says "Approved one more round"; "stop and park" was the chief's own ask.
Why
Operator decision 847 (11-08): "we need to understand why we sometime park or close tickets and it feels like the chief forgo/give up. Which is the behavior I'm trying to correct", and decision 835: "no go can't be auto closed". The same drift has recurred (9264, the five unrecorded signatures, 6829 for 79 generations). The rule is structural over instructional: on the second drift, a gate, not more prose.
Plan
1. Release request: the --decision check and the O- record write, in scripts/jira/src/commands/release.ts, plus the decision-454 standing record.
2. Refusal wake: the rm-run report path emits one chief-facing line per refused request of that kind (fold HIMMEL-8674 defect 1, or link it).
3. Hold lines: the parser and the counting in scripts/handover/chief-kit/tick.sh and chief-wait.sh (fold HIMMEL-9493 plan 1, or link it), plus the Blocked on you feed.
4. Docs: docs/handover/chief-sections/release-manager.md and the waiter section say the two forms.
DoD
- An INTAKE for an operator-directed or High ticket without --decision is refused with the command that fixes it; with --decision it writes an O- record that the release manager then reads.
- A refused request of that kind produces one chief wake that names key, ruling and fix.
- A pool-disposition line with no authority and no wake counts as unhandled and is listed with its generation age; a fired wake or an outside-PR hold is flagged stale.
- Replaying the 11-08 chief docs through the new parser flags at least the audit's S1 wrong rows: 6829, 8823, 8967, 9001, 9190, 9264, 9271, 9292, 8935, 9517.
Proof
- RED then GREEN rows in scripts/jira/src/release tests (missing --decision is refused; the O- record is written) and in scripts/handover/chief-kit/test-tick-fields.sh (a bare hold line counts as unhandled; a wake line does not).
- Corpus replay over the HIMMEL-nextleg-2026-11-0* chief docs, with the flagged-key list pasted, matching the audit table.
- Negative control: a line citing a real O- record, and a line with a dated wake, are both left alone.
Agent detail
Design first (minerva): it touches the release engine (core) and the waiter. Prior art: HIMMEL-8674, HIMMEL-9493, HIMMEL-9605 (Blocked on you), specs/audits/VD-v113-waits-and-signatures-2026-11-08.md (the signature loop), specs/audits/HIMMEL-838-astra-instability-audit-2026-11-08.md RC2 and RC3. Opus high.

## Comments

### Yotam Leopold — 2026-11-08T05:08:02.812+0100

[release-ruling R-v1.1.3-3224] RULING R-v1.1.3-3224 Q-v1.1.3-3327 INTAKE HIMMEL-9622 none backlog→backlog BACKLOG backlog sector=Planning & tracking — defer:operator record places the key in v1.1.3, not v1.1.4: RM ruling, no membership change. The request to place HIMMEL-9622 in v1.1.4 is refused. HIMMEL-9622 is a High task in To Do with no fixVersion. The operator's newest word on it, O-v1.1.3-0349 (decision 847), names HIMMEL-9622 with op add from backlog to v1.1.3. A v1.1.4 placement would contradict that record and the operator's rule to finish v1.1.3 first (O-v1.1.3-0101, O-v1.1.3-0204). HIMMEL-9616 being frozen in v1.1.3 is no reason to send its follow-up to the next version. The chief should re-request an add from backlog to v1.1.3 citing O-v1.1.3-0349, which covers it exactly. Op none: nothing is written, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-09T03:04:18.218+0100

[release-ruling R-v1.1.3-3326] RULING R-v1.1.3-3326 Q-v1.1.3-3432 INTAKE HIMMEL-9622 add backlog→v1.1.3 ADMIT current sector=Planning & tracking — receipt: Operator ruling. HIMMEL-9622, a High task in To Do with no fixVersion, is added from backlog to v1.1.3 under O-v1.1.3-0349 (decision 847). That record names HIMMEL-9622 with op add from backlog to v1.1.3, so it covers this request exactly. This is the re-request R-v1.1.3-3224 asked for. It is not an emergency placement. R-v1.1.3-3224 was op none, and no ruling or baseline is in effect for the key in v1.1.3, so this supersedes nothing.
Authority: operator O-v1.1.3-0349. Audit copy; the release ledger is the record.
