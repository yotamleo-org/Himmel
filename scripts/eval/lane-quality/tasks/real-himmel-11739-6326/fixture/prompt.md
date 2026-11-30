# Safety & enforcement: a critic verdict comes only from the critic's own return

Impact
A fake "plan clean" message could get a plan signed, so an operator can sign a plan that was never really checked, as happened to HIMMEL-11644.
What
A critic verdict file is written only from the critic subagent's own final return, never from a completion notice. The seal step refuses any return it cannot tie to the critic's own output.
Why
On 2026-11-28 a forged PLAN CLEAN notice reached worker N91644b and was saved as the round-8 verdict and sealed. Signing chief F signed HIMMEL-11644 on it as O-v1.1.3-1380, and decision 1658 voids that signature. The forged notice was a bare task-notification block inside the worker's own transcript: task-id a3ebddcff6b5842a6, summary 'Agent "Round-8 plan closure critic" completed', and a full return ending in PLAN CLEAN. It had no tool-use-id, no output-file and no system-notification frame, so it was most likely the worker's own output posing as a harness notice. It arrived while the critic was still running. The real round-8 return is PLAN FINDINGS 2 (G2 reopened, R1 regression).
Plan
1. Find where the notice was accepted: read the worker's save step that writes <spec>.critic-plan-rN.md, and the seal script scripts/handover/chief-kit/critic-seal.sh.
2. Make critic-seal.sh refuse any return the critic subagent did not write itself, by matching the verdict file against the Write call in the critic transcript.
3. Add a test in the chief-kit suite: a bare task-notification block is refused, and a return that matches the critic's own Write call is sealed.
DoD
- A bare task-notification block with no tool-use-id, no output-file and no system-notification frame is refused by critic-seal.sh, and the refusal names the cause.
- A verdict file that matches the critic's own Write call is sealed as before.
- The new test passes, and it fails when the refusal check is removed.
Proof
The chief-kit test output showing the refused notice case and the accepted critic-return case, plus the failing output with the refusal check removed.
Agent detail
Writes: scripts/handover/chief-kit/critic-seal.sh and its test under scripts/handover/chief-kit/. Suites: the chief-kit tests (test-critic-findings.sh and neighbours). Critic return files are named <spec>.critic-plan-r<n>.md (HIMMEL-11644 example: specs/designs/HIMMEL-11644-model-effort-lane-router.md.critic-plan-r8.md in the state repo). Read-only reference: the worker doc HIMMEL-11644-N91644b-router-plan-2026-11-28.md in the luna handovers root.

## What to deliver

Make the change this ticket asks for, in this repository. It is checked by these test files, which you may add to or change:

- `scripts/handover/chief-kit/test-critic-findings.sh`

The checks it must pass include:

- `scripts/handover/chief-kit/test-critic-findings.sh`: control: an honest critic return seals (0)
- `scripts/handover/chief-kit/test-critic-findings.sh`: control: the honest return holds one seal line
- `scripts/handover/chief-kit/test-critic-findings.sh`: control: a return holding one well-framed notice seals (0)
- `scripts/handover/chief-kit/test-critic-findings.sh`: a return that names the tag in a span, a double-backtick span or a fence (also a four-backtick one) seals; a raw bare block after a fence, in an unclosed fence or with fragmented ids is refused with the cause and the bytes unchanged
- `scripts/handover/chief-kit/test-critic-findings.sh`: a bare task-notification block is refused, names the cause, and leaves the file untouched
- `scripts/handover/chief-kit/test-critic-findings.sh`: the refusal says no tool-use-id or output-file frame
- `scripts/handover/chief-kit/test-critic-findings.sh`: the mutant lost the refusal line and nothing else
- `scripts/handover/chief-kit/test-critic-findings.sh`: mutant: the notice row fails with the refusal check removed
- `scripts/handover/chief-kit/test-critic-findings.sh`: mutant: the forged notice with a valid final verdict is sealed (0)
- `scripts/handover/chief-kit/test-critic-findings.sh`: a bare block is refused whether its tags sit before it or after it, on its line or the next, or it follows a framed block, closed or not
- `scripts/handover/chief-kit/test-critic-findings.sh`: mutant: each of those six forgeries is sealed
- `scripts/handover/chief-kit/test-critic-findings.sh`: a scan that cannot run refuses (1) and names it
- `scripts/handover/chief-kit/test-critic-findings.sh`: and leaves the verdict untouched

Run the tests you touch before you finish. Report what you changed and what you checked.
