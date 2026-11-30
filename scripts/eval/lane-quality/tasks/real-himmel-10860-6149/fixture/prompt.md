# Safety & enforcement: the chief brings a stopped bypass launcher back without the operator

Impact
When the bypass launcher stops (it stops itself whenever its own code changes on main), the operator has to paste a restart command into his own terminal before any guarded launch can be approved. Today that left a go-gate fix waiting for hours and he never got a go code.
What
The chief can bring a stopped or stale bypass launcher back up without the operator, while a guard bypass still needs the operator's go code.
Why
The operator asked for it in v1.1.3 (decision 1303). The launcher stops on every merge that touches it, so this happens often.
Plan
1. Design (minerva or spec page, critic pass first): why the launcher must start outside any Claude session today (a session must not grant itself guard-off launches) and which restart path keeps that property, e.g. a systemd user unit or a watcher the operator enables once, which restarts on the stop/stale signal from the checkout HEAD.
2. Build the chosen route; the chief's action is a request (a file or a systemctl --user restart), never starting the daemon from inside a session.
3. Doctor check: launcher down or stale is a WARN naming the restart route.
4. Docs: update docs/internals/bypass-launch-route.md "Starting and stopping it".
DoD
- After a merge that changes bypass-launchd.sh, the launcher is running the new code with no operator step, shown in daemon.log start lines.
- A request still needs the operator's go code; a test proves a session cannot approve its own request.
- The doctor shows the launcher state.
Proof
Live on the station: touch the stop file, observe the restart with no operator action; then one harmless guarded request approved by a go code. RED control: a session-started launcher is still refused (CLAUDECODE set).
Agent detail
Files: scripts/station-ops/bypass-launchd.sh, docs/internals/bypass-launch-route.md, the doctor. Current behaviour: the daemon refuses to start with CLAUDECODE set and holds on a STALE hold when its own blob ids change (.hold file, stop file). This touches a guard (who can start the guard-off launcher): the design needs the operator's sign-off before build.

## What to deliver

Make the change this ticket asks for, in this repository. It is checked by these test files, which you may add to or change:

- `scripts/handover/chief-kit/test-station-sync.sh`

The checks it must pass include:

- `scripts/handover/chief-kit/test-station-sync.sh`: 3 docs only runs no mapped step
- `scripts/handover/chief-kit/test-station-sync.sh`: R1 a launcher path runs the step
- `scripts/handover/chief-kit/test-station-sync.sh`: R1 launcher path: step line
- `scripts/handover/chief-kit/test-station-sync.sh`: R1 launcher path: first line is the dated SYNC line
- `scripts/handover/chief-kit/test-station-sync.sh`: R1 docs only still runs the step
- `scripts/handover/chief-kit/test-station-sync.sh`: R1 docs only: step line
- `scripts/handover/chief-kit/test-station-sync.sh`: R1 docs only: station ok
- `scripts/handover/chief-kit/test-station-sync.sh`: R1 docs only: first line is the dated SYNC line
- `scripts/handover/chief-kit/test-station-sync.sh`: R1 restarted: the step's line follows the STEP line
- `scripts/handover/chief-kit/test-station-sync.sh`: R1-order bypass_daemon is the first step
- `scripts/handover/chief-kit/test-station-sync.sh`: R1b a failing gh still runs the step
- `scripts/handover/chief-kit/test-station-sync.sh`: R1b and names the gh failure
- `scripts/handover/chief-kit/test-station-sync.sh`: R1b current: the state reads unverified only
- `scripts/handover/chief-kit/test-station-sync.sh`: R1b inactive: the marker joins the state
- `scripts/handover/chief-kit/test-station-sync.sh`: R1b failed: the marker joins the state
- `scripts/handover/chief-kit/test-station-sync.sh`: R2a a failing step reports its rc
- `scripts/handover/chief-kit/test-station-sync.sh`: R2a and is not OK
- `scripts/handover/chief-kit/test-station-sync.sh`: R2a state agrees
- `scripts/handover/chief-kit/test-station-sync.sh`: R2b an inactive unit prints its line
- `scripts/handover/chief-kit/test-station-sync.sh`: R2b and is not OK
- `scripts/handover/chief-kit/test-station-sync.sh`: R2b state agrees
- `scripts/handover/chief-kit/test-station-sync.sh`: R2c an off unit prints its line
- `scripts/handover/chief-kit/test-station-sync.sh`: R2c and is not flagged
- `scripts/handover/chief-kit/test-station-sync.sh`: R2e the copy list is not empty
- `scripts/handover/chief-kit/test-station-sync.sh`: R2e validity: the copied step prints its header
- `scripts/handover/chief-kit/test-station-sync.sh`: R2e validity: and an inactive line
- `scripts/handover/chief-kit/test-station-sync.sh`: R2e the real re-render reaches the sync
- `scripts/handover/chief-kit/test-station-sync.sh`: R2e validity: a current unit prints no header
- `scripts/handover/chief-kit/test-station-sync.sh`: R2e a current unit is OK
- `scripts/handover/chief-kit/test-station-sync.sh`: R3 the stubbed run completed
- `scripts/handover/chief-kit/test-station-sync.sh`: R3 the sync names neither unit
- `scripts/handover/chief-kit/test-station-sync.sh`: R3 control: a direct restart is caught by the stubs
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d the heal runs the plugins step
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d the heal never runs the bypass step
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d the marker is carried forward
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d the state keeps the marker
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d and files no false owed row
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d no owed row exists

Run the tests you touch before you finish. Report what you changed and what you checked.
