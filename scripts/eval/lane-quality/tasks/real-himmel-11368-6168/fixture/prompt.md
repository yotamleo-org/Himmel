# Safety & enforcement: a heal clears the bypass launcher marker once the launcher is up

Impact
After the operator brings a stopped bypass launcher back with himmelctl bypass restart, the chief's status line keeps saying the station is behind on the launcher until the next merge the chief handles, which can be hours away. The doctor shows the launcher as fine while the status line says it is not, so the operator is told two different things about one fact.
What
Make the station sync's heal re-run himmel-update's bypass_daemon step when the station state carries a bypass_daemon-inactive or bypass_daemon-failed marker, so the marker is rewritten from fresh output and clears once the launcher is up.
Why
HIMMEL-10860 (S1) makes the station sync mark an enabled but stopped launcher bypass_daemon-inactive. A heal carries that marker forward but never re-checks the unit (invariant I2: a heal never runs the step), and only the sync writes the state file, so the marker stays until the next handled merge. A one-off bypass_daemon-failed (for example a bus hiccup on the try-restart) sticks the same way. This was spec critic finding G2 (round 4), built as signed in S1 and deferred here.
Plan
1. In scripts/handover/chief-kit/station-sync.sh, map bypass_daemon-* in the heal's state read to the bypass_daemon step, as plugins maps to marketplace, and rewrite the marker from the step's fresh output.
2. Change invariant I2 in the route doc and the script header to: a heal runs the step only when the state carries a bypass_daemon-* marker.
3. Update the heal rows in scripts/handover/chief-kit/test-station-sync.sh (R2(d)) to assert the marker clears under a current stub and stays under an inactive stub.
DoD
- A heal on a state of BEHIND:bypass_daemon-inactive reads STATION=OK when the step prints nothing (current), and keeps the marker when the step prints inactive:; a test row asserts each.
- A heal whose state carries no bypass_daemon-* marker still never runs the step.
- The route doc and the script header state the new I2.
Proof
test-station-sync.sh rows with a RED row on the current behaviour (marker carried, step not run) and a negative control (no marker, no step).
Agent detail
Follow-up of HIMMEL-10860, spec critic r4 finding G2. Files: scripts/handover/chief-kit/station-sync.sh, scripts/handover/chief-kit/test-station-sync.sh, docs/internals/bypass-launch-route.md. The heal back-off stamp (30 min) applies to a marker heal too; decide whether a marker-only heal should bypass it.

## What to deliver

Make the change this ticket asks for, in this repository. It is checked by these test files, which you may add to or change:

- `scripts/handover/chief-kit/test-station-sync.sh`

The checks it must pass include:

- `scripts/handover/chief-kit/test-station-sync.sh`: R2d a marker-only state runs the step
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d and a current unit clears the marker
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d the state reads ok
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d a still-stopped unit is asked again
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d and keeps the marker
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d a failed marker beside plugins runs the bypass step
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d and the marketplace step
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d a current unit clears the failed marker
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d the marker is rewritten from the fresh output
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d a failing step rewrites the marker to failed
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d and files one owed row
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d control: the heal ran
- `scripts/handover/chief-kit/test-station-sync.sh`: R2d control: no marker, no bypass step

Run the tests you touch before you finish. Report what you changed and what you checked.
